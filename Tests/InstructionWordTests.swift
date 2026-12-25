import Testing
@testable import i860Xp

struct InstructionWordTests {
    @Test func fieldsAndTargets() {
        // bla r3, r5, -2 at 0x1000: split immediate -2 = dest field 0x1F, low bits 0x7FE.
        let word = InstructionWord(0x2D << 26 | 5 << 21 | 0x1F << 16 | 3 << 11 | 0x7FE)
        #expect(word.source1 == 3 && word.source2 == 5 && word.destination == 31)
        #expect(word.splitImmediate == UInt32(bitPattern: -2))
        #expect(word.shortTarget(at: 0x1000) == 0x0FFC)
        #expect(InstructionWord(0x1A << 26 | 0x03FF_FFFF).longTarget(at: 0x1000) == 0x1000)
        #expect(InstructionWord(0x8000).immediate == 0xFFFF_8000)
    }

    @Test func loopCountMatchesTheLCCRule() {
        let cases: [(UInt32, UInt32, Bool)] = [(1, UInt32(bitPattern: -1), true), (0, UInt32(bitPattern: -1), false),
                                               (0x7FFF_FFFF, 1, true), (0x8000_0000, UInt32(bitPattern: -1), false)]
        for (counter, step, continues) in cases {
            let count = BranchOps.LoopCount.step(counter, by: step)
            #expect(count.next == counter &+ step && count.continues == continues)
        }
    }
}

struct PendingTransferTests {
    @Test func branchesDecideWithoutRunningTheirSlot() {
        var (cpu, _) = machine([])
        cpu.pc = 0x1000
        cpu[r: 4] = 3
        cpu[r: 5] = UInt32(bitPattern: -1)
        let loop = BranchOps.branchLoop(&cpu, Asm.bla(5, 4, -2))
        #expect(loop == BranchOps.PendingTransfer(target: 0x0FFC, effect: .loop(continues: true)))
        #expect(cpu[r: 4] == 2 && cpu.pc == 0x1000 && cpu.executed == 0)

        cpu[r: 6] = 0x4000
        let call = BranchOps.callIndirect(&cpu, Asm.calli(6))
        #expect(call == BranchOps.PendingTransfer(target: 0x4000))
        #expect(cpu[r: 1] == 0x1008 && cpu.pc == 0x1000)
    }
}
