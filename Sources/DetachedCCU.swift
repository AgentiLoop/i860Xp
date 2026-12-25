// The i860 XP's detached concurrency control unit (DCCU): a page of memory-mapped CCU
// registers that ld.x and st.x reach instead of memory while ccr says "internal CCU only".
// Manual: Intel i860 Microprocessor Family Programmer's Reference Manual, 240875-001, May 1991,
//   Chapter 6 (6.2-6.5, Table 6-1) and sections 3.12-3.14; Intel i860 XP Microprocessor Data Book,
//   240874-001, §2.2.12-2.2.14, §2.5 (Figure 2.8, Table 2.7).
//
// Rules, by section:
//   §3.12, Table 3-6  ccr CO (bit 3) and DO (bit 2) both set: internal CCU only. CCUBASE is the
//             high bits of ccr, on an 8 KB boundary (bit 12 must be zero). Bit positions read
//             from Figure 2.8 (field separators and leader lines; the scan's text lost them).
//   §6.3      the DCCU is the first (user) page at CCUBASE; accesses to it are served by the
//             DCCU, no bus cycle; addressed by virtual address. The second page is ordinary memory.
//   §6.4      the register is named by address bits 11..3 (Table 6-1); loads from other
//             addresses return zero, stores to them have no effect. Bits 2..0 are not decoded.
//   §6.5      cbr_i load: all ones; store to cbr_0: NEWCURR <- 0, InLoop <- 1, others no effect.
//             cget load: NEWCURR <- NEWCURR + 1, result NEWCURR. cnewcurr load/store: NEWCURR.
//             cstat load: STAT. cstat, cstatci, cstatn stores: InLoop <- bit 0, Nested <- bit 1.
//             cstatci load: STAT, then InLoop <- 0 if Nested = 0. cstatn load: STAT, then
//             Nested <- InLoop. cclm store: nothing. cver load: zero.
//             "A store to cget and a load from cclm have undefined results": nothing and zero here.
//   §3.14     STAT: InLoop bit 0, Nested bit 1, Detached bit 2 (always ccr DO).
//   §6.5 programming notes: DCCU accesses take the same data-access traps as other ld.x and st.x.
//   §6.3      a DCCU access that misses the TLB does not load the PTE (restoreTranslations); it is
//             still translated, so the data-access traps of the programming notes are taken.
// Departure: byte and short loads extend the low bits of the value as
// memory loads do (the manual leaves widths other than ld.l undefined).

@usableFromInline enum DetachedCCU {
    @usableFromInline static let on: UInt32 = 1 << 3, detachedOnly: UInt32 = 1 << 2

    /// The DCCU register at `address` while ccr has CO and DO set and the address is in the
    /// first page at CCUBASE; its offset within the page.
    @inlinable @inline(__always) static func register(_ cpu: inout i860Xp, _ address: UInt32) -> UInt32? {
        let ccr = cpu.c[.ccr]
        guard ccr & (on | detachedOnly) == on | detachedOnly, address & ~0xFFF == ccr & 0xFFFF_E000 else { return nil }
        return address & 0xFFF
    }

    /// §6.3 "Accesses to the DCCU that cause a TLB miss do not cause the PTE to be loaded into the
    /// TLB": the TLB goes back to what it held before the access was translated (for its traps).
    /// The recent-page shortcuts are dropped, since they must not outlive a TLB entry.
    @inlinable static func restoreTranslations(_ cpu: inout i860Xp, _ saved: PageCache) {
        guard cpu.c[.dirbase] & Consts.dirbaseATE != 0 else { return }
        cpu.pageCache = saved
        cpu.readPageMemo.wipe()
        cpu.writePageMemo.wipe()
        cpu.fetchPageMemo.wipe()
    }

    /// ld.x in the DCCU page: translated for its traps (TLB left as it was), then the register.
    /// Out of line, so ordinary loads never carry the saved TLB.
    @inlinable @inline(never)
    static func loadInteger<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, at address: UInt32, _ register: UInt32,
                                          size: UInt32, memory: inout Bus) {
        let tlb = cpu.pageCache
        guard cpu.dataAddress(address, write: false, size: size, memory: &memory) != nil else { return }
        restoreTranslations(&cpu, tlb)
        let raw = load(&cpu, register)
        cpu.setR(i860Xp.dest(opword), size == 4 ? raw : InstructionWord.widen(raw & (size == 1 ? 0xFF : 0xFFFF), width: size * 8))
    }

    /// st.x in the DCCU page, as loadInteger.
    @inlinable @inline(never)
    static func storeInteger<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt32, at address: UInt32, _ register: UInt32,
                                           size: UInt32, memory: inout Bus) {
        let tlb = cpu.pageCache
        guard cpu.dataAddress(address, write: true, size: size, memory: &memory) != nil else { return }
        restoreTranslations(&cpu, tlb)
        store(&cpu, value, register)
    }

    @inlinable static func status(_ cpu: inout i860Xp) -> UInt32 {
        UInt32(cpu.ccuState & 3) | (cpu.c[.ccr] & detachedOnly)
    }

    /// A load from DCCU offset `offset`.
    @inlinable static func load(_ cpu: inout i860Xp, _ offset: UInt32) -> UInt32 {
        switch offset >> 3 {
        case 0x000...0x00F: return 0xFFFF_FFFF                       // cbr_i
        case 0x1EC:                                                  // cget
            cpu.ccuCount &+= 1
            return cpu.ccuCount
        case 0x1F8: return cpu.ccuCount                              // cnewcurr
        case 0x1F9: return status(&cpu)                              // cstat
        case 0x1FA:                                                  // cstatci
            let stat = status(&cpu)
            if cpu.ccuState & 2 == 0 { cpu.ccuState &= ~1 }
            return stat
        case 0x1FB:                                                  // cstatn
            let stat = status(&cpu)
            cpu.ccuState = cpu.ccuState & ~2 | (cpu.ccuState & 1) << 1
            return stat
        default: return 0                                            // cver, cclm, undecoded
        }
    }

    /// A store of `value` to DCCU offset `offset`.
    @inlinable static func store(_ cpu: inout i860Xp, _ value: UInt32, _ offset: UInt32) {
        switch offset >> 3 {
        case 0x000:                                                  // cbr_0 starts a loop
            cpu.ccuCount = 0
            cpu.ccuState |= 1
        case 0x1F8: cpu.ccuCount = value                             // cnewcurr
        case 0x1F9, 0x1FA, 0x1FB: cpu.ccuState = UInt8(value & 3)    // cstat, cstatci, cstatn
        default: break                                               // cbr_1..15, cclm, cget, undecoded
        }
    }
}
