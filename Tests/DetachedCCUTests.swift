import Testing
@testable import i860Xp

/// The N11's detached CCU through ld.l and st.l (family manual 240875-001, Chapter 6; data book
/// 240874-001, §2.2.12-2.2.14, §2.5).
@Suite struct DetachedCCUTests {
    // DCCU offsets (Table 6-1): cbr_0 $000, cbr_3 $018, cget $F60, cnewcurr $FC0, cstat $FC8,
    // cstatci $FD0, cstatn $FD8, cclm $FE8, cver $FF8.
    static let base: UInt32 = 0x4_0000

    /// An N11 running `body` with r2 = CCUBASE and ccr = `ccr` stored by st.c first.
    static func run(_ body: [UInt32], ccr: UInt32, model: i860XpModel = .n11) -> (i860Xp, TestBus) {
        let program = Asm.li(base, 2) + Asm.li(ccr, 3) + [Asm.stc(3, .ccr)] + body + [Asm.nop, Asm.nop]
        var (cpu, bus) = machine(program)
        cpu.reset(interruptPin: false, model: model)
        cpu.pc = 0x1000
        let writesBefore = bus.writes
        step(&cpu, &bus, 5 + body.count)
        bus.writes -= writesBefore
        return (cpu, bus)
    }

    @Test func theRegistersBehaveAsChapterSixSays() {
        let body = [
            Asm.stl(0, 0x000, 2),                         // cbr_0: NEWCURR 0, InLoop
            Asm.ldl(0xF60, 2, 4), Asm.ldl(0xF60, 2, 5),   // cget twice: 1, 2
            Asm.ldl(0xFC0, 2, 6),                         // cnewcurr: 2
            Asm.ldl(0xFC8, 2, 7),                         // cstat: InLoop | Detached
            Asm.ldl(0x018, 2, 8),                         // cbr_3: all ones
            Asm.ldl(0xFF8, 2, 9),                         // cver: 0
            Asm.ldl(0x120, 2, 10),                        // undecoded: 0
            Asm.ldl(0xFD8, 2, 11),                        // cstatn: STAT, then Nested <- InLoop
            Asm.ldl(0xFD0, 2, 12),                        // cstatci: Nested set, InLoop stays
            Asm.ldl(0xFC8, 2, 16),                        // so cstat still shows both
            Asm.stl(0, 0xFC8, 2),                         // cstat <- 0
            Asm.ldl(0xFC8, 2, 13),                        // Detached only
            Asm.stl(4, 0xFC0, 2), Asm.ldl(0xF60, 2, 14),  // cnewcurr <- 1, cget: 2
            Asm.stl(8, 0x008, 2), Asm.ldl(0xFC0, 2, 15),  // cbr_1 store: nothing
            Asm.stl(8, 0xFE8, 2),                         // cclm store: nothing
        ]
        let (cpu, bus) = Self.run(body, ccr: Self.base | 0xC)
        #expect([4, 5, 6, 7].map { cpu[r: $0] } == [1, 2, 2, 5])
        #expect(cpu[r: 8] == 0xFFFF_FFFF && cpu[r: 9] == 0 && cpu[r: 10] == 0)
        #expect(cpu[r: 11] == 5 && cpu[r: 12] == 7 && cpu[r: 13] == 4)
        #expect(cpu[r: 14] == 2 && cpu[r: 15] == 2 && cpu[r: 16] == 7)
        #expect(bus.writes == 0)                          // nothing reached memory
    }

    @Test func cstatciClearsInLoopOnlyOutsideANest() {
        let body = [Asm.stl(0, 0x000, 2), Asm.ldl(0xFD0, 2, 4), Asm.ldl(0xFC8, 2, 5)]
        let (cpu, _) = Self.run(body, ccr: Self.base | 0xC)
        #expect(cpu[r: 4] == 5 && cpu[r: 5] == 4)
    }

    /// Only CO = DO = 1 maps the DCCU, and only its first page.
    @Test func otherwiseLoadsAndStoresReachMemory() {
        let body = [Asm.stl(3, 0xF60, 2), Asm.ldl(0xF60, 2, 4)]
        for ccr in [Self.base, Self.base | 0x8, Self.base | 0x4] {
            let (cpu, bus) = Self.run(body, ccr: ccr)
            #expect(cpu[r: 4] == ccr && bus.writes == 4, "ccr \(ccr)")
        }
        let (legacy, legacyBus) = Self.run([Asm.ldl(0xF60, 2, 4)], ccr: Self.base | 0xC, model: .n10)
        #expect(legacy[r: 4] == 1 && legacyBus.writes == 0)
        // The second page at CCUBASE is ordinary memory in DCCU-only mode.
        let (cpu, bus) = Self.run([Asm.stl(3, 0x1F60, 2), Asm.ldl(0x1F60, 2, 4)], ccr: Self.base | 0xC)
        #expect(cpu[r: 4] == Self.base | 0xC && bus.writes == 4)
    }

    /// DCCU accesses take the usual data-access traps: a misaligned cget traps and counts nothing.
    @Test func misalignedAccessesTrapFirst() {
        let (cpu, _) = Self.run([Asm.imm(0x05, 0xF62 | 1, 2, 4)], ccr: Self.base | 0xC)
        #expect(cpu[.psr] & Consts.psrDAT != 0 && cpu.ccuCount == 0 && cpu[r: 4] == 0)
    }
}

/// §6.3: with paging on, a DCCU access that misses the TLB leaves it unloaded; an ordinary
/// access to the same page loads it; a not-present page still traps.
@Test func dccuAccessesDoNotLoadTheTLB() {
    let base = DetachedCCUTests.base
    let program = Asm.li(base, 2) + Asm.li(base | 0xC, 3) + [Asm.stc(3, .ccr), Asm.ldl(0xF60, 2, 4), Asm.ldl(0x1F60, 2, 5), Asm.nop]
    var (cpu, bus) = machine(program)
    cpu.reset(interruptPin: false, model: .n11)
    cpu.pc = 0x1000
    bus.writeLittleLong(0x0001_1067, at: 0x10000)                         // DIR 0: page table at $11000
    bus.writeLittleLong(0x0000_1067, at: 0x11000 + 1 * 4)                 // the code page
    bus.writeLittleLong(base | 0x67, at: 0x11000 + (base >> 12) * 4)      // DCCU page
    bus.writeLittleLong(base + 0x1000 | 0x67, at: 0x11000 + (base >> 12 + 1) * 4)
    cpu[.dirbase] = 0x10000 | 1
    step(&cpu, &bus, 6)
    #expect(cpu[r: 4] == 1 && cpu.pageCache.findAssociative(page: base >> 12) == nil)
    step(&cpu, &bus, 1)
    #expect(cpu.pageCache.findAssociative(page: base >> 12 + 1) != nil)

    // Not present: the DCCU load traps and counts nothing.
    var (absent, absentBus) = machine(program)
    absent.reset(interruptPin: false, model: .n11)
    absent.pc = 0x1000
    absentBus.writeLittleLong(0x0001_1067, at: 0x10000)
    absentBus.writeLittleLong(0x0000_1067, at: 0x11000 + 1 * 4)
    absent[.dirbase] = 0x10000 | 1
    step(&absent, &absentBus, 6)
    #expect(absent[.psr] & Consts.psrDAT != 0 && absent.ccuCount == 0)
}
