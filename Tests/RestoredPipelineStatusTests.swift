import Testing
@testable import i860Xp

struct RestoredPipelineStatusTests {
    private let update: UInt32 = 1 << 4
    private let multiplierMask: UInt32 = 0x0000_1E00
    private let adderMask: UInt32 = 0x01C1_E000

    @Test func restoredStatusTravelsWithEachUnit() {
        var cpu = i860Xp()
        cpu[r: 2] = update | multiplierMask | adderMask
        cpu.storeControl(Asm.stc(2, .fsr))
        #expect(cpu[.fsr] & update == 0)
        #expect(cpu[.fsr] & (multiplierMask | adderMask) == 0)
        for _ in 0..<2 {
            cpu.multiply(Asm.fp(0x20, 0, 0, 0, Asm.piped))
        }
        #expect(cpu[.fsr] & multiplierMask == multiplierMask)
        #expect(cpu[.fsr] & adderMask == 0)
        for _ in 0..<2 {
            cpu.addOrSubtract(Asm.fp(0x30, 0, 0, 0, Asm.piped), subtracting: false)
        }
        #expect(cpu[.fsr] & adderMask == adderMask)
        cpu[.fsr] |= Consts.fsrFTE
        let beforeA = cpu.adder.exit, beforeM = cpu.multiplier.exit
        let trapped = cpu.resultExceptionTaken()
        #expect(trapped)
        #expect(cpu.adder.exit == beforeA && cpu.multiplier.exit == beforeM)
        #expect(cpu[.fsr] & (Consts.fsrAO | Consts.fsrMO) == Consts.fsrAO | Consts.fsrMO)
    }

    // Intel 240329-003 §7.4.1, p. 7-6: enabling FTE after a masked dual
    // range result reaches T does not make its later use a source exception.
    @Test func maskedOverflowReachesTThroughInstructions() {
        var cpu = i860Xp()
        cpu[f: 2] = Float.greatestFiniteMagnitude.bitPattern
        cpu[f: 3] = Float(2).bitPattern
        cpu.dualOperation(Asm.fp(0x09, 2, 3, 0, Asm.ss))
        for _ in 0..<3 {
            cpu.dualOperation(Asm.fp(0x02, 0, 0, 0, Asm.ss))
        }
        let transferred = DualOps.specialInput(cpu.t, wide: false)
        #expect(transferred == UInt64(Float.infinity.bitPattern))
        #expect(!cpu.trapQueued)
        cpu[r: 2] = Consts.fsrFTE
        cpu.storeControl(Asm.stc(2, .fsr))
        cpu.dualOperation(Asm.fp(0x01, 0, 0, 0, Asm.ss))
        #expect(!cpu.trapQueued)
        #expect(cpu[.fsr] & Consts.fsrSE == 0)
    }
    @Test(arguments: [false, true])
    func normalStatusRestorationPreservesOtherUnit(clearMultiplier: Bool) {
        var cpu = i860Xp()
        cpu[f: 2] = Float.infinity.bitPattern
        cpu.floatingPoint(Asm.fp(0x30, 2, 0, 4, Asm.piped))
        cpu.floatingPoint(Asm.fp(0x20, 0, 0, 6, Asm.piped))
        cpu[r: 2] = update | (clearMultiplier ? Consts.fsrAO : Consts.fsrMO)
        cpu.storeControl(Asm.stc(2, .fsr))
        #expect(cpu.adder.entry.reloadedFlags == (clearMultiplier ? Consts.fsrAO : 0))
        #expect(cpu.multiplier.entry.reloadedFlags == (clearMultiplier ? 0 : Consts.fsrMO))
        #expect(cpu.adder.entry.single == Float.infinity.bitPattern)
        cpu[r: 2] = Consts.fsrFTE
        cpu.storeControl(Asm.stc(2, .fsr))
        for _ in 0..<2 {
            cpu.floatingPoint(Asm.fp(clearMultiplier ? 0x20 : 0x30, 0, 0, 0, Asm.piped))
        }
        let trapped = cpu.resultExceptionTaken()
        #expect(!trapped, "The restored normal unit does not report the other unit's first-stage status")
        #expect(clearMultiplier ? cpu.adder.entry.reloadedFlags == Consts.fsrAO : cpu.multiplier.entry.reloadedFlags == Consts.fsrMO)
    }

    @Test(arguments: [Asm.ss, Asm.dd])
    func restoredExceptionSurvivesMaskedReports(precision: UInt32) {
        var cpu = i860Xp()
        cpu.multiply(Asm.fp(0x20, 0, 0, 0, Asm.piped | precision))
        cpu[r: 2] = update | Consts.fsrMO
        cpu.storeControl(Asm.stc(2, .fsr))
        for _ in 0..<(precision == Asm.dd ? 1 : 2) {
            cpu.floatingPoint(Asm.fp(0x20, 0, 0, 0, Asm.piped | precision))
        }
        // Advancing only the adder while FTE is clear must not consume M history.
        cpu.floatingPoint(Asm.fp(0x30, 0, 0, 0, Asm.piped))
        cpu[r: 2] = Consts.fsrFTE
        cpu.storeControl(Asm.stc(2, .fsr))
        let before = FPPipes.multiplierOutput(&cpu, stages: 3)
        cpu.floatingPoint(Asm.fp(0x30, 0, 0, 0, Asm.piped))
        #expect(cpu.trapQueued)
        #expect(FPPipes.multiplierOutput(&cpu, stages: 3) == before)
        #expect(cpu[.fsr] & Consts.fsrMO != 0)
        #expect(cpu[.fsr] & Consts.fsrRR == 0)
    }

    @Test func updateClearDoesNotReplaceFirstStageStatus() {
        var cpu = i860Xp()
        cpu[r: 2] = update | Consts.fsrAO | Consts.fsrMO
        cpu.storeControl(Asm.stc(2, .fsr))
        cpu[r: 2] = Consts.fsrFTE
        cpu.storeControl(Asm.stc(2, .fsr))
        #expect(cpu.adder.entry.reloadedFlags == Consts.fsrAO)
        #expect(cpu.multiplier.entry.reloadedFlags == Consts.fsrMO)
    }

    @Test func restoredHistoryParticipatesInStateAndReset() {
        var cpu = i860Xp()
        let original = cpu
        cpu[r: 2] = update | Consts.fsrMO
        cpu.storeControl(Asm.stc(2, .fsr))
        cpu[r: 2] = 0
        #expect(!cpu.hasSameState(as: original))
        var slot = PipeSlot()
        slot.load(cpu.multiplier.entry)
        #expect(slot.reloadedFlags == Consts.fsrMO)
        slot.set(single: 0)
        #expect(slot.reloadedFlags == nil)
        cpu.reset()
        var fresh = i860Xp()
        fresh.reset()
        #expect(cpu.hasSameState(as: fresh))
    }

    @Test func scalarOverwriteDiscardsRestoredPipelineHistory() {
        var cpu = i860Xp()
        cpu[r: 2] = update | Consts.fsrAO | Consts.fsrMO
        cpu.storeControl(Asm.stc(2, .fsr))
        cpu.floatingPoint(Asm.fp(0x20, 0, 0, 0, Asm.ss))
        cpu.floatingPoint(Asm.fp(0x30, 0, 0, 0, Asm.ss))
        cpu[r: 2] = Consts.fsrFTE
        cpu.storeControl(Asm.stc(2, .fsr))
        let trapped = cpu.resultExceptionTaken()
        #expect(!trapped)
        #expect(cpu.adder.entry.reloadedFlags == nil && cpu.adder.exit.reloadedFlags == nil)
        #expect(cpu.multiplier.entry.reloadedFlags == nil && cpu.multiplier.exit.reloadedFlags == nil)
    }

    @Test func restoredOverflowTrapsThroughInstructionExecution() {
        let multiply = Asm.fp(0x20, 0, 0, 0, Asm.piped)
        var (cpu, bus) = machine([
            Asm.stc(2, .fsr), multiply, multiply, Asm.stc(3, .fsr),
            Asm.fp(0x30, 0, 0, 0, Asm.piped), Asm.nop
        ])
        cpu[r: 2] = update | Consts.fsrMO
        cpu[r: 3] = Consts.fsrFTE
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0x1010)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[.fir] == 0x1010)
        #expect(cpu[.psr] & Consts.psrFT != 0)
        #expect(cpu[.fsr] & Consts.fsrMO != 0)
    }
}
