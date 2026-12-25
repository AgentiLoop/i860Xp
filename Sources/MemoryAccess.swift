// Data-access path: breakpoint and alignment faults, data address translation with the
// per-direction recent-page shortcut, byte-order lanes for 8/16/32-bit data and wide-operand word
// placement.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   section 3.5 (data breakpoint, db); section 7.6 (alignment and data-access faults); Chapter 3
//   epsr BE (byte order).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   §3.5      db traps an access overlapping its address: low bits ignored by operand width,
//             BR guards reads and BW writes, the trap comes before the update (breaksOn).
//   §7.6, Appendix A  a misaligned operand is a data-access fault (isMisaligned).
//   page 3-5  BE clear: little-endian; BE set complements the low three address bits (Lane).
//   Chapter 4  data addresses are translated when dirbase ATE is set.
// Not from the manual: the NeXTdimension's lane wiring. The board joins the processor's eight byte
// lanes to its memory reversed within each aligned eight bytes, so the processor's byte P is the
// bus's byte P ^ 7. Hence Lane complements the low bits when BE is clear, not when it is set as
// page 3-5 has it (the two complements cancel), and laneAddress swaps the words of a wide operand.
// The board's side of this is in MacXT's NeXTdimension specification
// (Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md, section 4.13), with tests on the board.

@usableFromInline enum DataPort {

    /// Little-endian mode reaches a datum of `width` bytes by flipping these low address bits.
    @usableFromInline enum Lane: UInt32 {
        case byte = 7, short = 6, long = 4

        @inlinable func busAddress(_ cpu: inout i860Xp, _ physical: UInt32) -> UInt32 {
            cpu.c[.epsr] & Consts.epsrBE != 0 ? physical : physical ^ rawValue
        }
    }

    // MARK: checks made before translation

    /// True when db watches this access (BW for writes, BR for reads) and it overlaps db at `size`.
    @inlinable @inline(__always) static func breaksOn(_ cpu: inout i860Xp, _ address: UInt32, size: UInt32,
                                                      write: Bool) -> Bool {
        let armed = cpu.c[.psr] & (write ? Consts.psrBW : Consts.psrBR) != 0
        let granule = ~(size &- 1)
        return armed && address & granule == cpu.c[.db] & granule
    }

    @inlinable @inline(__always) static func isMisaligned(_ cpu: inout i860Xp, _ address: UInt32, size: UInt32) -> Bool {
        address & (size &- 1) != 0
    }

    // MARK: translation

    /// The physical address of a data access, or nil once a data-access fault has been raised.
    @inlinable @inline(__always) static func dataAddress<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, write: Bool,
                                                                       size: UInt32,
                                                                       memory: inout Bus) -> UInt32? {
        if breaksOn(&cpu, address, size: size, write: write) || isMisaligned(&cpu, address, size: size) {
            TrapUnit.raise(&cpu, Consts.psrDAT)
            return nil
        }
        cpu.dataAccess = cpu.lockState != .none ? DataCacheUnit.locked : 0
        guard cpu.c[.dirbase] & Consts.dirbaseATE != 0 else {
            TrapUnit.finishLockStep(&cpu)
            return address
        }
        let key = PageTranslator.pageKey(&cpu, address)
        let remembered = write ? cpu.writePageMemo : cpu.readPageMemo
        if remembered.key == key {
            cpu.dataAccess |= remembered.flags
            TrapUnit.finishLockStep(&cpu)
            return remembered.frame | address & 0xFFF
        }
        return translatedDataAddress(&cpu, address, key: key, write: write, memory: &memory)
    }

    /// Paging on and the recent page missed: a full translation that refreshes it. Kept out of
    /// line so neither paging off nor a recent-page hit carries the page-walk frame.
    @inlinable @inline(never)
    static func translatedDataAddress<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, key: UInt32, write: Bool,
                                                    memory: inout Bus) -> UInt32? {
        guard let physical = PageTranslator.mapAddress(&cpu, address, write: write, memory: &memory) else {
            // The sequence is still open: a trap "before or during" the access that would have
            // closed it sets IL (240875-001 §7.14).
            TrapUnit.raise(&cpu, Consts.psrDAT)
            return nil
        }
        TrapUnit.finishLockStep(&cpu)
        let flags = (PageTranslator.cachedTranslation(&cpu, address >> 12)?.flags ?? 0) & (Consts.pageWriteThrough | Consts.pageCacheDisable)
        cpu.dataAccess |= flags
        let fresh = PageMemo(key: key, frame: physical & 0xFFFF_F000, flags: flags)
        if write { cpu.writePageMemo = fresh } else { cpu.readPageMemo = fresh }
        return physical
    }

    // MARK: the bus, through the N11 data cache

    /// A data read at a bus address, through the data cache (which only fills where KEN# allows).
    @inlinable @inline(__always) static func busRead<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, size: Int,
                                                                   pipelined: Bool = false, memory: inout Bus) -> UInt32 {
        DataCacheUnit.read(&cpu, address, size: size, pipelined: pipelined, memory: &memory)
    }

    @inlinable @inline(__always) static func busWrite<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt32, _ address: UInt32,
                                                                    size: Int, memory: inout Bus) {
        DataCacheUnit.write(&cpu, value, address, size: size, memory: &memory)
    }

    // MARK: narrow data through the byte-order lanes

    @inlinable @inline(__always) static func read8<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) -> UInt8 {
        UInt8(truncatingIfNeeded: busRead(&cpu, Lane.byte.busAddress(&cpu, address), size: 1, memory: &memory))
    }

    @inlinable @inline(__always) static func read16<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) -> UInt16 {
        UInt16(truncatingIfNeeded: busRead(&cpu, Lane.short.busAddress(&cpu, address), size: 2, memory: &memory))
    }

    @inlinable @inline(__always) static func read32<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) -> UInt32 {
        busRead(&cpu, Lane.long.busAddress(&cpu, address), size: 4, memory: &memory)
    }

    @inlinable @inline(__always) static func write8<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt8, _ address: UInt32,
                                                                  memory: inout Bus) {
        busWrite(&cpu, UInt32(value), Lane.byte.busAddress(&cpu, address), size: 1, memory: &memory)
    }

    @inlinable @inline(__always) static func write16<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt16, _ address: UInt32,
                                                                   memory: inout Bus) {
        busWrite(&cpu, UInt32(value), Lane.short.busAddress(&cpu, address), size: 2, memory: &memory)
    }

    @inlinable @inline(__always) static func store32<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt32, _ address: UInt32,
                                                                   memory: inout Bus) {
        busWrite(&cpu, value, Lane.long.busAddress(&cpu, address), size: 4, memory: &memory)
    }

    // MARK: wide operands

    /// Bus address of 32-bit word `index` (0 = least significant) of a 64/128-bit operand;
    /// words swap within each 8-byte granule and byte order is not applied.
    @inlinable @inline(__always) static func laneAddress(_ cpu: inout i860Xp, _ address: UInt32, _ index: UInt32) -> UInt32 {
        address &+ (index ^ 1) << 2
    }
}
