import Testing
@testable import i860Xp

struct ExecutionSequencingTests {
    @Test func highWordEntryDoesNotExecuteLowWord() {
        var (cpu, bus) = machine([Asm.addui(9, 0, 2), Asm.addui(7, 0, 3)])
        cpu.pc = 0x1004
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 2] == 0 && cpu[r: 3] == 7)
        #expect(cpu.pc == 0x1008 && cpu.executed == 1)
    }

    @Test(arguments: [false, true])
    func trapStopsSequentialWork(high: Bool) {
        var (cpu, bus) = machine(high ? [Asm.nop, Asm.trap] : [Asm.trap, Asm.addui(7, 0, 3)])
        step(&cpu, &bus, high ? 2 : 1)
        #expect(cpu.pc == Consts.vectorAddress)
        #expect(cpu[.fir] == (high ? 0x1004 : 0x1000))
        #expect(cpu.executed == (high ? 2 : 1))
        #expect(cpu[r: 3] == 0)
    }

    @Test func suppressedFloatingPointIsRetriedAfterPairedCoreTrap() {
        var (cpu, bus) = machine([Asm.fp(0x30, 2, 3, 4, Asm.dual), Asm.trap])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        cpu[.psr] = Consts.psrKNF
        cpu[f: 2] = Float(2).bitPattern
        cpu[f: 3] = Float(3).bitPattern
        cpu.cycle(memory: &bus)
        #expect(cpu[f: 4] == 0)
        #expect(cpu.psr(Consts.psrKNF))
        #expect(cpu[.fir] == 0x1000)
    }

    /// §7.7: an interrupt is taken between instructions, and in single mode each is a unit.
    @Test func interruptIsSampledAfterEachSingleInstruction() {
        var (cpu, bus) = machine([Asm.addui(1, 2, 2), Asm.addui(1, 2, 2)])
        cpu[.psr] = Consts.psrIM
        bus.interruptRequest = true
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 2] == 1 && cpu.executed == 1)
        #expect(cpu.pc == Consts.vectorAddress && cpu[.fir] == 0x1004)
        #expect(cpu.psr(Consts.psrIN) && !cpu.psr(Consts.psrIM))
    }

    @Test func delayPairRunsBeforeBranchRedirect() {
        var (cpu, bus) = machine([Asm.fnop | Asm.dual, Asm.br(4),
            Asm.fp(0x30, 2, 3, 4, Asm.dual), Asm.addui(7, 0, 5), Asm.nop, Asm.nop])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        cpu[f: 2] = Float(2).bitPattern
        cpu[f: 3] = Float(3).bitPattern
        cpu.cycle(memory: &bus)
        #expect(cpu[f: 4] == Float(5).bitPattern && cpu[r: 5] == 7)
        #expect(cpu.pc == 0x1018 && cpu.executed == 4)
    }
    @Test func suppressionDoesNotReachTheSecondFloatingInstruction() {
        let add = Asm.fp(0x30, 2, 3, 4, Asm.ss)
        var (cpu, bus) = machine([add, Asm.fp(0x30, 2, 3, 5, Asm.ss)])
        cpu[.psr] = Consts.psrKNF
        cpu[f: 2] = Float(2).bitPattern
        cpu[f: 3] = Float(3).bitPattern
        step(&cpu, &bus, 2)
        #expect(cpu[f: 4] == 0)
        #expect(cpu[f: 5] == Float(5).bitPattern)
        #expect(!cpu.psr(Consts.psrKNF))
        #expect(cpu.executed == 2)
    }

    @Test func redirectedLowWordDoesNotIssueItsFetchedNeighbor() {
        var (cpu, bus) = machine([Asm.bc(3), Asm.addui(7, 0, 3), Asm.nop, Asm.nop])
        cpu[.psr] = Consts.psrCC
        cpu.cycle(memory: &bus)
        #expect(cpu.pc == 0x1010)
        #expect(cpu.executed == 1 && cpu[r: 3] == 0)
    }
}
