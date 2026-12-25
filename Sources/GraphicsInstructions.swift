// Graphics unit: fxfr, fiadd/fisub, faddp/faddz with the MERGE register,
// fzchkl/fzchks z-buffer compares and form.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   section 2.5 (pixel formats); section 6.7 (fxfr); Appendix A
//   and Table A-2 (faddp, faddz, MERGE, fzchkl, fzchks, form, fiadd, fisub).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   240875-001 pages 8-32, 8-34  faddp and faddz add their operands as one 64-bit integer.
//   Table A-2  faddp MERGE fields and shifts per pixel size; faddz shifts MERGE 16 and loads 31..16
//             and 63..48 (blendMerge).
//   Appendix A  fzchkl/fzchks: PM shifted right by 2 (or 4), PM[i+6] (or PM[i+4]) <- fsrc2(i) <=
//             fsrc1(i) unsigned, fdest(i) the smaller, MERGE <- 0. form: fdest <- fsrc1 OR MERGE,
//             MERGE <- 0.
//   §6.7      fxfr is a scalar graphics-unit instruction; the graphics result is lost.
//   Appendix D  the G column: faddp, faddz, fiadd, fisub, form, fzchkl, fzchks, fxfr.
//   §2.5      the unit always works on 64 bits of pixels.

@usableFromInline enum PixelOps {

    @inlinable @inline(__always) static func operands(_ cpu: inout i860Xp, _ opword: UInt32) -> (UInt64, UInt64) {
        (cpu.fPair(InstructionWord(opword).source1), cpu.fPair(InstructionWord(opword).source2))
    }

    // MARK: transfers and integer arithmetic

    @inlinable static func transferToInteger(_ cpu: inout i860Xp, _ opword: UInt32) {
        cpu.setR(InstructionWord(opword).destination, cpu.f[InstructionWord(opword).source1])
        FPPipes.holdGraphics(&cpu, PipeSlot())
    }

    @inlinable static func integerAddOrSubtract(_ cpu: inout i860Xp, _ opword: UInt32, subtracting: Bool) {
        func combine<T: FixedWidthInteger>(_ a: T, _ b: T) -> T { subtracting ? a &- b : a &+ b }
        var outcome = PipeSlot()
        if opword & 0x100 != 0 {
            let (a, b) = operands(&cpu, opword)
            outcome.set(double: combine(a, b))
        } else {
            outcome.set(single: combine(cpu.f[InstructionWord(opword).source1], cpu.f[InstructionWord(opword).source2]))
        }

        FPPipes.finishGraphics(&cpu, opword, outcome)
    }

    // MARK: adds that merge
    // Both add "exactly as fiadd.dd does - in one 64-bit operation" (240875-001 pages 8-32 and
    // 8-34): a field's carry reaches the next. Only their effect on MERGE differs.

    /// Shifts MERGE right and drops in the top `shift` bits of each `width`-bit lane of a new sum.
    @inlinable @inline(__always) static func blendMerge(_ cpu: inout i860Xp, shift: UInt64, width: UInt64, _ sum: UInt64) {
        // One set bit per lane, times the top `shift` bits of a lane.
        let keep = UInt64.max / ((1 << width) - 1) * (((1 << shift) - 1) << (width - shift))
        cpu.merge = (cpu.merge >> shift) & ~keep | sum & keep
    }

    @inlinable static func addWithPixelMerge(_ cpu: inout i860Xp, _ opword: UInt32) {
        let pixelSize = (cpu.c[.psr] & Consts.psrPS) >> Consts.psrPSShift
        let (a, b) = operands(&cpu, opword)
        let sum = a &+ b
        switch pixelSize {
        case 0: blendMerge(&cpu, shift: 8, width: 16, sum)
        case 1: blendMerge(&cpu, shift: 6, width: 16, sum)
        case 2: blendMerge(&cpu, shift: 8, width: 32, sum)
        default: break // 32-bit pixels leave MERGE alone
        }
        cpu.pixelResult(opword, sum)
    }

    @inlinable static func addWithZMerge(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let sum = a &+ b
        blendMerge(&cpu, shift: 16, width: 32, sum)
        cpu.pixelResult(opword, sum)
    }

    // MARK: z-buffer and merge

    /// Per lane, keeps the smaller (unsigned) value and shifts a "b ≤ a" bit into the top of PM.
    @inlinable static func zBufferCheck(_ cpu: inout i860Xp, _ opword: UInt32, sixteenBit: Bool) {
        let (a, b) = operands(&cpu, opword)
        let width: UInt64 = sixteenBit ? 16 : 32
        let lanes = Int(64 / width)
        let laneMask: UInt64 = (1 << width) &- 1
        var indexMask = UInt64(cpu.c[.psr] >> Consts.psrPMShift) >> UInt64(lanes)
        var nearest: UInt64 = 0
        for lane in 0..<lanes {
            let shift = UInt64(lane) * width
            let (x, y) = ((a >> shift) & laneMask, (b >> shift) & laneMask)
            nearest |= min(x, y) << shift
            if y <= x { indexMask |= 1 << UInt64(8 - lanes + lane) }
        }
        cpu.c[.psr] = cpu.c[.psr] & ~Consts.psrPM | UInt32(indexMask & 0xFF) << Consts.psrPMShift
        cpu.merge = 0
        cpu.pixelResult(opword, nearest)
    }

    @inlinable static func orWithMerge(_ cpu: inout i860Xp, _ opword: UInt32) {
        let combined = cpu.fPair(InstructionWord(opword).source1) | cpu.merge
        cpu.merge = 0
        cpu.pixelResult(opword, combined)
    }
}
