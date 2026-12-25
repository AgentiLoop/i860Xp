import Testing
@testable import i860Xp

struct ShadowRewriteTests {
    @Test(arguments: [false, true])
    func delayedCallLinksAfterTheWholeSlot(dual: Bool) {
        var (cpu, bus) = machine([Asm.fnop | Asm.dual, Asm.call(6),
            Asm.fp(0x30, 2, 3, 4, Asm.ss | Asm.dual), Asm.addui(7, 0, 5)])
        cpu.pc = 0x1004
        cpu.mode = dual ? ModeSchedule(dual: true, pairsOwed: 1) : ModeSchedule()
        cpu[f: 2] = Float(2).bitPattern
        cpu[f: 3] = Float(3).bitPattern
        cpu.cycle(memory: &bus)
        #expect(cpu[f: 4] == Float(5).bitPattern)
        #expect(cpu[r: 5] == (dual ? 7 : 0))
        #expect(cpu[r: 1] == (dual ? 0x1010 : 0x100C))
        #expect(cpu.pc == 0x1020)
        #expect(cpu.executed == (dual ? 3 : 2))
    }

    @Test func faultingCompanionNamesTheDelayPair() {
        var (cpu, bus) = machine([Asm.fnop | Asm.dual, Asm.br(6),
            Asm.fnop | Asm.dual, Asm.ldl(0, 2, 5)])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        cpu[r: 2] = 1
        cpu.cycle(memory: &bus)
        #expect(cpu.pc == Consts.vectorAddress)
        #expect(cpu[.fir] == 0x1008)
        #expect(cpu.psr(Consts.psrDAT))
        #expect(cpu[r: 5] == 0)
    }
    /// bla, 240875-001 page 7-16: "Execute one more sequential instruction / IF LCC THEN …". The
    /// test comes after the slot, so a slot that writes LCC decides the jump.
    @Test(arguments: [false, true], [false, true])
    func loopBranchTestsLCCAfterTheDelaySlot(taken: Bool, cached: Bool) {
        var (cpu, bus) = machine([Asm.bla(2, 3, 7), Asm.stc(4, .psr)])
        cpu[r: 2] = 1
        cpu[r: 3] = 2
        cpu[.psr] = taken ? 0 : Consts.psrLCC
        cpu[r: 4] = taken ? Consts.psrLCC : 0
        if cached { _ = cpu.instruction(at: 0x1000, memory: &bus) }
        cpu.cycle(memory: &bus)
        #expect(cpu.pc == (taken ? 0x1020 : 0x1008))
        #expect(cpu[r: 3] == 3)
        #expect(cpu[.psr] & Consts.psrLCC != 0)
        #expect(cpu.executed == 2)
    }

    /// call and calli: "r1 <- address of next sequential instruction + 4 (or + 8 in dual mode)"
    /// comes before "Execute one more sequential instruction".
    @Test(arguments: [false, true]) func theSlotSeesTheLink(indirect: Bool) {
        var (cpu, bus) = machine([indirect ? Asm.calli(8) : Asm.call(6), Asm.adds(1, 0, 5)])
        cpu[r: 8] = 0x101C
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 5] == 0x1008 && cpu[r: 1] == 0x1008 && cpu.pc == 0x101C)
    }

    /// A transfer that carries the entry into dual mode has a pair for its slot.
    @Test func theLinkPassesTheFirstPairOfDualMode() {
        let enter = Asm.fp(0x30, 0, 0, 0, Asm.ss | Asm.dual)
        for (transfer, taken) in [(Asm.call(6), true), (Asm.calli(8), true), (Asm.bct(6), false)] {
            var (cpu, bus) = machine([enter, transfer, enter, Asm.addui(7, 0, 5), Asm.nop, Asm.nop])
            cpu[r: 8] = 0x1020
            step(&cpu, &bus, taken ? 4 : 2)
            #expect(cpu[r: 5] == (taken ? 7 : 0))
            #expect(taken ? cpu[r: 1] == 0x1010 && cpu.pc == 0x1020 : cpu.pc == 0x1010)
        }
    }

    /// A trap in calli's slot leaves r1 linked; fir - 4 holds the calli to execute again.
    @Test func aTrapInTheSlotKeepsTheLink() {
        var (cpu, bus) = machine([Asm.calli(8), Asm.trap])
        cpu[r: 8] = 0x2000
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 1] == 0x1008 && cpu[.fir] == 0x1004 && cpu[r: 8] == 0x2000)
        #expect(cpu[.epsr] & Consts.epsrDI != 0)
    }
}
