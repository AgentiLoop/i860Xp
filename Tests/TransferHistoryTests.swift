import Testing
@testable import i860Xp

struct TransferHistoryTests {
    // Intel 240329-003 §7.4.1, p. 7-6: masked dual-operation overflow or
    // underflow left in T does not cause a source exception after FTE is enabled.
    @Test(arguments: [false, true], [false, true])
    func maskedRangeResultSurvivesTrapEnable(wide: Bool, overflow: Bool) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        let precision = wide ? Asm.dd : Asm.ss
        if wide {
            cpu.setFPair(2, (overflow ? Double.greatestFiniteMagnitude : Double.leastNormalMagnitude).bitPattern)
            cpu.setFPair(4, (overflow ? Double(2) : Double(0.5)).bitPattern)
        } else {
            cpu[f: 2] = (overflow ? Float.greatestFiniteMagnitude : Float.leastNormalMagnitude).bitPattern
            cpu[f: 4] = (overflow ? Float(2) : Float(0.5)).bitPattern
        }
        // DPC 9 multiplies fsrc1 * fsrc2 without using a holding register.
        cpu.floatingPoint(Asm.fp(9, 2, 4, 8, precision | Asm.piped))
        // DPC 0 advances the product without copying it into T yet.
        for _ in 0..<(wide ? 1 : 2) {
            cpu.floatingPoint(Asm.fp(0, 0, 0, 8, precision | Asm.piped))
        }
        // DPC 2 copies the retiring M result into T; the A input is A feedback.
        cpu.floatingPoint(Asm.fp(2, 0, 0, 8, precision | Asm.piped))
        let stored = cpu.t
        #expect(i860Xp.isBadInput(DualOps.specialInput(stored, wide: wide), double: wide))
        cpu.c[.fsr] = Consts.fsrFTE
        // DPC 1 reads T, while the other three inputs are valid zeros.
        cpu.floatingPoint(Asm.fp(1, 0, 0, 8, precision | Asm.piped))
        #expect(!cpu.trapQueued)
        #expect(cpu.c[.fsr] & Consts.fsrSE == 0)
        #expect(cpu.t == stored)

        var otherSource = cpu
        otherSource.c[.fsr] = Consts.fsrFTE
        otherSource.kr = wide ? Double.infinity.bitPattern : DualOps.widenSingleSpecial(Float.infinity.bitPattern)
        otherSource.floatingPoint(Asm.fp(1, 0, 0, 8, precision | Asm.piped))
        #expect(otherSource.trapQueued)

        var overwritten = cpu
        overwritten.c[.fsr] = Consts.fsrFTE
        overwritten.t = stored
        overwritten.floatingPoint(Asm.fp(1, 0, 0, 8, precision | Asm.piped))
        #expect(overwritten.trapQueued)

        var changedPrecision = cpu
        changedPrecision.c[.fsr] = Consts.fsrFTE
        changedPrecision.floatingPoint(Asm.fp(1, 0, 0, 8, (wide ? Asm.ss : Asm.dd) | Asm.piped))
        #expect(changedPrecision.trapQueued)

        var compared = cpu
        compared.tMaskedPrecision = nil
        #expect(!cpu.hasSameState(as: compared))
        compared = cpu
        compared.reset(interruptPin: false)
        #expect(compared.tMaskedPrecision == nil)
    }

    @Test func pipelineLoadsPreserveAndFreshWritesClearHistory() {
        var source = PipeSlot.fresh(payload: UInt64(Float.infinity.bitPattern), wide: false)
        source.maskedRangeResult = true
        var destination = PipeSlot()
        destination.load(source)
        #expect(destination.maskedRangeResult)
        destination.set(single: 0)
        #expect(!destination.maskedRangeResult)
        destination.load(source)
        destination.set(double: 0)
        #expect(!destination.maskedRangeResult)
    }

    @Test func invalidOperandDoesNotAcquireRangeHistory() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu[f: 2] = Float.infinity.bitPattern
        cpu[f: 4] = Float(1).bitPattern
        cpu.floatingPoint(Asm.fp(9, 2, 4, 8, Asm.ss | Asm.piped))
        #expect(!cpu.multiplier.entry.maskedRangeResult)
    }
}
