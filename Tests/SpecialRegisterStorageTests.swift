import Testing
@testable import i860Xp

struct SpecialRegisterStorageTests {
    @Test func singleFieldsHaveExplicitPadding() {
        let examples: [(UInt32, UInt64)] = [
            (0, 0), (0x8000_0000, 0x8000_0000_0000_0000),
            (0x3F80_0000, 0x07F0_0000_0000_0000),
            (0xC020_0000, 0x8804_0000_0000_0000),
            (0x7FFF_FFFF, 0x0FFF_FFFF_E000_0000)
        ]
        for (single, padded) in examples {
            #expect(DualOps.widenSingleSpecial(single) == padded)
            #expect(DualOps.specialInput(padded, wide: false) == UInt64(single))
            #expect(DualOps.specialInput(padded, wide: true) == padded)
        }
    }

    @Test(arguments: [1, 5])
    func singleConstantWriteReplacesEveryBit(route: Int) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.kr = .max
        cpu.ki = .max
        cpu[f: 2] = Float(-2.5).bitPattern
        cpu.dualOperation(Asm.fp(UInt32(route), 2, 0, 0, Asm.ss | Asm.piped))
        #expect((route == 1 ? cpu.kr : cpu.ki) == 0x8804_0000_0000_0000)
        #expect((route == 1 ? cpu.ki : cpu.kr) == UInt64.max)
    }

    @Test func transferWriteAndSingleOperandReadUsePaddedFormat() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.t = .max
        cpu.multiplier.exit = i860Xp.makeLatch(false, 0, -2.5)
        cpu.dualOperation(Asm.fp(2, 0, 0, 0, Asm.ss | Asm.piped))
        #expect(cpu.t == 0x8804_0000_0000_0000)
        cpu.adder.exit = PipeSlot()
        cpu.dualOperation(Asm.fp(3, 0, 0, 0, Asm.ss | Asm.piped))
        #expect(cpu.adder.entry.single == Float(-2.5).bitPattern)
    }

    @Test func manualZeroSequenceClearsDirtySpecialRegisters() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        // Dirty padding is permitted here, but the decoded operand must be finite:
        // all-one bits decode as NaN, whose first product survives into T.
        cpu.kr = DualOps.widenSingleSpecial(Float(5).bitPattern) | 0x7000_0000_1FFF_FFFF
        cpu.ki = DualOps.widenSingleSpecial(Float(7).bitPattern) | 0x7000_0000_1FFF_FFFF
        cpu.t = DualOps.widenSingleSpecial(Float(11).bitPattern) | 0x7000_0000_1FFF_FFFF
        cpu.multiplier.entry = i860Xp.makeLatch(false, 0, 2)
        cpu.multiplier.middle = i860Xp.makeLatch(false, 0, 3)
        cpu.multiplier.exit = i860Xp.makeLatch(false, 0, 4)
        for _ in 0..<3 {
            cpu.dualOperation(Asm.fp(3, 0, 0, 0, Asm.ss | Asm.piped))
        }
        cpu.dualOperation(Asm.fp(7, 0, 0, 0, Asm.ss | Asm.piped))
        #expect(cpu.kr == 0 && cpu.ki == 0 && cpu.t == 0)
    }

    @Test func maskedAllOneClearingSequencePreservesNaNTrace() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.c[4] &= ~Consts.fsrFTE
        cpu.kr = .max
        cpu.ki = .max
        cpu.t = .max
        cpu.multiplier.entry = i860Xp.makeLatch(false, 0, 2)
        cpu.multiplier.middle = i860Xp.makeLatch(false, 0, 3)
        cpu.multiplier.exit = i860Xp.makeLatch(false, 0, 4)
        for expectedTransfer: Float in [4, 3, 2] {
            cpu.dualOperation(Asm.fp(3, 0, 0, 0, Asm.ss | Asm.piped))
            #expect(cpu.kr == 0 && cpu.ki == UInt64.max)
            #expect(cpu.t == DualOps.widenSingleSpecial(expectedTransfer.bitPattern))
            #expect(!cpu.trapQueued)
        }
        // The first NaN * zero product has reached the retiring stage.
        #expect(Float(bitPattern: cpu.multiplier.exit.single).isNaN)
        cpu.dualOperation(Asm.fp(7, 0, 0, 0, Asm.ss | Asm.piped))
        #expect(cpu.kr == 0 && cpu.ki == 0)
        #expect(Float(bitPattern: UInt32(DualOps.specialInput(cpu.t, wide: false))).isNaN)
        #expect(!cpu.trapQueued)
    }

    @Test func allOneOperandsTrapBeforeClearingWhenEnabled() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.c[4] |= Consts.fsrFTE
        cpu.kr = .max
        cpu.ki = .max
        cpu.t = .max
        cpu.multiplier.entry = i860Xp.makeLatch(false, 0, 2)
        cpu.multiplier.middle = i860Xp.makeLatch(false, 0, 3)
        cpu.multiplier.exit = i860Xp.makeLatch(false, 0, 4)
        let before = cpu
        cpu.dualOperation(Asm.fp(3, 0, 0, 0, Asm.ss | Asm.piped))
        #expect(cpu.trapQueued)
        #expect(cpu.c[4] & Consts.fsrSE != 0)
        #expect(cpu.c[1] & Consts.psrFT != 0)
        #expect(cpu.kr == before.kr && cpu.ki == before.ki && cpu.t == before.t)
        #expect(cpu.multiplier.entry == before.multiplier.entry && cpu.multiplier.middle == before.multiplier.middle && cpu.multiplier.exit == before.multiplier.exit)
        #expect(cpu.adder.entry == before.adder.entry && cpu.adder.middle == before.adder.middle && cpu.adder.exit == before.adder.exit)
        #expect(cpu.multiplier.depth == before.multiplier.depth)
    }

    @Test func doubleConstantWritePreservesItsEntireEncoding() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.setFPair(2, Double(-2.5).bitPattern)
        cpu.dualOperation(Asm.fp(1, 2, 0, 0, Asm.dd | Asm.piped))
        #expect(cpu.kr == Double(-2.5).bitPattern)
    }
}
