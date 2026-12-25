// i860 XP (N11) model compatibility and behaviour: I/O,
// interrupt-acknowledge and special-cycle escapes, the pipeline-use trap and the autoincrement
// trap marker.
// Manual: Intel i860 XP (N11) Microprocessor Data Book, 240874-001, May 1991: section 2.2.4
//   (epsr), sections 2.2.10-2.2.12 (extra control registers),
//   section 10 (new instructions); see Documentation/N11-model.md.
//
// N11 rules, by section of data book 240874-001:
//   Table 2.11  epsr after RESET: type 2, DCS 2, PEF and BEF set (resetEPSR).
//   §2.2.4     epsr PEF, BEF, BS, DI, AI, PT, PI, SO; DI/AI marked at trap entry (markTrap);
//              PT refuses pipelined use with an instruction trap, PI records it (admitPipelineUse).
//   §2.2.10-2.2.12  bear, ccr, p0-p3.
//   §10        ldio, stio, ldint, scyc: privileged, no effect in user mode, affected by BE.
//              Assumption: a byte or short result is sign-extended (the book shows only
//              idest <- port.x(src2)).
//   §2.2.6     traps clear BL.
// See Documentation/N11-model.md.

/// The i860 XP (N11) execution model.
public enum i860XpModel: Sendable, Equatable {
    case n11

    /// Source compatibility only; this spelling selects XP, not XR.
    @available(*, deprecated, renamed: "n11")
    public static var n10: Self { .n11 }

    /// XP type and data-cache size, with parity and bus error flags set after RESET.
    @inlinable var resetEPSR: UInt32 { 0x02 | 2 << 18 | Consts.epsrPEF | Consts.epsrBEF }
}

@usableFromInline enum N11Features {

    // MARK: core escape 8...11 — ldio, stio, ldint, scyc

    /// Operand bytes from opword bits 10..9 (0 byte, 1 short, 2 long); 3 is reserved.
    @inlinable static func ioSize(_ opword: UInt32) -> UInt32? {
        let code = opword >> 9 & 3
        return code == 3 ? nil : 1 << code
    }

    /// The lane an I/O operand uses: like a data access, BE clear complements the low bits.
    @inlinable static func ioAddress(_ cpu: inout i860Xp, _ address: UInt32, size: UInt32) -> UInt32 {
        guard !cpu.c.bigEndian else { return address }
        return address ^ (size == 1 ? 7 : size == 2 ? 6 : 4)
    }

    @inlinable static func widen(_ value: UInt32, size: UInt32) -> UInt32 {
        switch size {
        case 1: UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: value)))
        case 2: UInt32(bitPattern: Int32(Int16(truncatingIfNeeded: value)))
        default: value
        }
    }

    /// Returns false when the escape code is not one of the N11's four.
    @inlinable static func escape<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, code: UInt32,
                                                memory: inout Bus) -> Bool {
        guard (8...11).contains(code) else { return false }
        guard let size = ioSize(opword) else { cpu.unrecognized(); return true }
        // Privileged: in user mode these do nothing at all.
        if cpu.c.psr(Consts.psrU) { return true }
        let port = ioAddress(&cpu, cpu.r[InstructionWord(opword).source2], size: size)
        let width = Int(size)
        switch code {
        case 8: cpu.setR(InstructionWord(opword).destination, widen(memory.readIO(at: port, size: width), size: size))
        case 9: memory.writeIO(cpu.r[InstructionWord(opword).source1], at: port, size: width)
        case 10: cpu.setR(InstructionWord(opword).destination,
                          widen(memory.interruptAcknowledge(at: port, size: width), size: size))
        default: memory.specialCycle(at: port, size: width)
        }
        // They are bus cycles, so they close a lock sequence just as a load or store does.
        TrapUnit.finishLockStep(&cpu)
        return true
    }

    // MARK: pipeline-use trap (epsr PT / PI)

    /// True for the instructions that advance a pipeline: P set, the dual operations,
    /// pfmul3.dd and the compares.
    @inlinable static func isPipelined(_ opword: UInt32) -> Bool {
        let op = opword & 0x7F
        return opword & 0x400 != 0 || op < 0x20 || op == 0x24 || op == 0x34 || op == 0x35
    }

    /// Called before an FP-escape or pfld instruction on the N11. With PT set the instruction
    /// is refused with an instruction trap; otherwise PI records pipelined use.
    /// Returns false when the instruction must not run. PI stays set once set, so with PI set
    /// and PT clear there is nothing to do.
    @inlinable @inline(__always) static func admitPipelineUse(_ cpu: inout i860Xp, _ opword: UInt32, loading: Bool) -> Bool {
        let epsr = cpu.c[.epsr]
        if epsr & (Consts.epsrPT | Consts.epsrPI) == Consts.epsrPI { return true }
        if epsr & Consts.epsrPT != 0 {
            cpu.c[.epsr] = epsr | Consts.epsrPI
            cpu.unrecognized()
            return false
        }
        if loading || isPipelined(opword) { cpu.c[.epsr] = epsr | Consts.epsrPI }
        return true
    }

    // MARK: autoincrement marker (epsr AI)

    /// fld/fst/pfld/pst.d/flush with bit 0 set, and bla.
    @inlinable static func autoIncrements(_ opword: UInt32) -> Bool {
        switch opword >> 26 {
        case 0x08...0x0B, 0x0D, 0x0F, 0x18, 0x19: opword & 1 != 0
        case 0x2D: true
        default: false
        }
    }

    // MARK: bus and parity errors (§2.2.4, §2.2.10, §2.8.6, §2.8.7, §4.2.5)

    /// A reported bus or parity error: ignored while BEF or PEF is set or bear has not been read
    /// since RESET or the last such trap; otherwise BEF or PEF, BS (supervisor at the time),
    /// bear (bits 31..3) and IN are set and the trap is taken, whatever IM or a lock says.
    /// True when it trapped.
    @inlinable static func busFaultTrap(_ cpu: inout i860Xp, _ fault: i860XpBusFault) -> Bool {
        let flags = Consts.epsrBEF | Consts.epsrPEF
        guard cpu.c[.epsr] & flags == 0, cpu.bearRead else { return false }
        var epsr = cpu.c[.epsr] | (fault.kind == .bus ? Consts.epsrBEF : Consts.epsrPEF)
        epsr = cpu.c.psr(Consts.psrU) ? epsr & ~Consts.epsrBS : epsr | Consts.epsrBS
        cpu.c[.epsr] = epsr
        cpu.c[.bear] = fault.address & ~7
        cpu.bearRead = false
        TrapUnit.raise(&cpu, Consts.psrIN)
        cpu.enterTrap(cpu.pc)
        return true
    }

    /// At trap entry: DI when the trap is in a delay slot, AI when an autoincrementing
    /// instruction raised it. Both describe this trap only.
    @inlinable static func markTrap(_ cpu: inout i860Xp) {
        var epsr = cpu.c[.epsr] & ~(Consts.epsrDI | Consts.epsrAI)
        if cpu.completion == .trappedInSlot { epsr |= Consts.epsrDI }
        if cpu.aiTrapped { epsr |= Consts.epsrAI }
        cpu.c[.epsr] = epsr
        cpu.aiTrapped = false
    }
}
