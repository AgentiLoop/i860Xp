import Testing
@testable import i860Xp

// Host scheduling contract, not Intel instruction timing or a hardware interrupt oracle.
// Derivation and boundary limits: Documentation/Independent-evidence-review.md, I2.
struct ExecutionPolicyTests {
    @Test(arguments: [0, -1])
    func nonpositiveBudgetDoesNotStartACycle(budget: Int) {
        var (cpu, bus) = machine([Asm.addui(1, 2, 2), Asm.addui(1, 2, 2)])
        bus.interruptRequest = true
        cpu[.psr] = Consts.psrIM
        #expect(cpu.run(memory: &bus, instructions: budget) == 0)
        #expect(cpu.pc == 0x1000 && cpu.executed == 0 && cpu[r: 2] == 0)
        #expect(!cpu.psr(Consts.psrIN))
    }

    /// Register-only instructions cached together may run past the budget by one; the first
    /// unit of an uncached pair does not.
    @Test(arguments: [false, true])
    func budgetOvershootIsOneRegisterInstruction(cached: Bool) {
        var (cpu, bus) = machine([Asm.addui(1, 2, 2), Asm.addui(1, 2, 2)])
        if cached { _ = cpu.instruction(at: 0x1000, memory: &bus) }
        let issued = cpu.run(memory: &bus, instructions: 1)
        #expect(issued == (cached ? 2 : 1))
        #expect(cpu[r: 2] == UInt32(issued) && cpu.pc == 0x1000 + UInt32(issued) * 4)
    }

    /// The bus is looked at after each access, not after each pair.
    @Test func aLoadInTheLowWordIsAStoppingPoint() {
        var (cpu, bus) = machine([Asm.ldl(0, 0, 3), Asm.addui(1, 2, 2)])
        _ = cpu.instruction(at: 0x1000, memory: &bus)
        cpu[.psr] = Consts.psrIM
        bus.interruptRequest = true
        #expect(cpu.run(memory: &bus, instructions: 1) == 1)
        #expect(cpu.pc == Consts.vectorAddress && cpu[.fir] == 0x1004 && cpu[r: 2] == 0)
    }

    @Test func attentionAtEntryStillAllowsTheFirstUnit() {
        var (cpu, bus) = machine([Asm.addui(1, 2, 2), Asm.addui(1, 2, 2)])
        bus.needsAttention = true
        #expect(cpu.run(memory: &bus, instructions: 100) == 1)
        #expect(cpu[r: 2] == 1 && cpu.pc == 0x1004)
    }

    @Test func delayedTransferCanExceedBudgetByMoreThanOne() {
        // Starting at the high word, br and its two dual-mode delay-slot words
        // form one host cycle. Intel §6.8 p. 6-40 requires both delay-slot words;
        // completing this cycle before returning for the budget is host policy.
        var (cpu, bus) = machine([Asm.nop, Asm.br(4),
                                  Asm.fnop | Asm.dual, Asm.addui(7, 0, 5),
                                  Asm.nop, Asm.nop])
        cpu.pc = 0x1004
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        #expect(cpu.run(memory: &bus, instructions: 1) == 3)
        #expect(cpu[r: 5] == 7 && cpu.pc == 0x1018)
    }
}
