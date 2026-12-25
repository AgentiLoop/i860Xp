import Testing
@testable import i860Xp

struct MultiplierHistoryTests {
    private func multiply(_ cpu: inout i860Xp, _ value: Double, wide: Bool, dual: Bool) {
        if wide {
            cpu.setFPair(2, value.bitPattern)
            cpu.setFPair(4, Double(1).bitPattern)
        } else {
            cpu[f: 2] = Float(value).bitPattern
            cpu[f: 4] = Float(1).bitPattern
        }
        let instruction = Asm.fp(dual ? 9 : 0x20, 2, 4, 8,
                                 (wide ? Asm.dd : Asm.sd) | (dual ? 0 : Asm.piped))
        if dual { cpu.dualOperation(instruction) } else { cpu.multiply(instruction) }
    }

    @Test(arguments: [false, true])
    func singleToDoubleRetiresOldThirdStage(dual: Bool) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        for value: Double in [11, 22, 33] { multiply(&cpu, value, wide: false, dual: dual) }
        multiply(&cpu, 44, wide: true, dual: dual)
        #expect(cpu.fPair(8) == Double(11).bitPattern)
        multiply(&cpu, 55, wide: true, dual: dual)
        #expect(cpu.fPair(8) == Double(33).bitPattern)
        #expect(cpu.multiplier.depth == 2)
    }

    @Test(arguments: [false, true])
    func doubleToSingleInsertsZero(dual: Bool) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        for value: Double in [11, 22] { multiply(&cpu, value, wide: true, dual: dual) }
        multiply(&cpu, 33, wide: false, dual: dual)
        #expect(cpu.fPair(8) == Double(11).bitPattern)
        #expect(cpu.multiplier.exit.value == 0 && !cpu.multiplier.exit.double)
        #expect(cpu[.fsr] & Consts.fsrMRP == 0)
        cpu.setFPair(8, 0)
        multiply(&cpu, 44, wide: false, dual: dual)
        #expect(cpu.fPair(8) == 0)
        multiply(&cpu, 55, wide: false, dual: dual)
        #expect(cpu.fPair(8) == Double(22).bitPattern)
    }

    @Test func mixedResultPrecisionDoesNotSelectAnotherFeedbackStage() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        for value: Double in [11, 22, 33] { multiply(&cpu, value, wide: false, dual: false) }
        cpu.setFPair(2, Double(2).bitPattern)
        cpu.dualOperation(Asm.fp(0, 2, 4, 8, Asm.sd | Asm.piped))
        #expect(cpu.adder.entry.value == Double(13).bitPattern)
    }

    @Test func depthDistinguishesOtherwiseIdenticalState() {
        var first = i860Xp()
        first.reset(interruptPin: false)
        var second = first
        first.multiplier.depth = 2
        second.multiplier.depth = 3
        #expect(!first.hasSameState(as: second))
        first.reset(interruptPin: false)
        #expect(first.multiplier.depth == 0)
    }
}
