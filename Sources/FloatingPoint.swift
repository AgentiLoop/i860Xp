// Floating-point escape (opcode 0x12): owed result-exception check, the 7-bit operation
// sub-decoder, the S/R/P instruction bits and the result-stage builder.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 6 (floating-point unit); Appendix A (the floating-point instructions); Appendix B (FP
//   escape, opcode 0x12); Appendix D (unit, SE and RE columns).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix B  opcode 0x12 is the FP escape; bit 10 P (pipelined), bit 8 S (double source),
//             bit 7 R (double result), bit 9 D (dual mode), operation code in bits 6..0.
//   §7.4.2    result exceptions are reported by the next FP instruction, fst.x or pst.x, which
//             then does not run (resultExceptionTaken at entry).
//   Appendix D  the unit column for each operation (A, M, G, A&M).
// See Documentation/Floating-point-unit.md.

@usableFromInline enum FPDispatch {
    /// Instruction bits shared by every FP operation.
    @usableFromInline enum Bit: UInt32 {
        case resultDouble = 0x080, sourceDouble = 0x100, pipelined = 0x400

        @inlinable func isSet(in opword: UInt32) -> Bool { opword & rawValue != 0 }
    }

    @inlinable @inline(__always) static func sourceIsDouble(_ opword: UInt32) -> Bool { Bit.sourceDouble.isSet(in: opword) }
    @inlinable @inline(__always) static func resultIsDouble(_ opword: UInt32) -> Bool { Bit.resultDouble.isSet(in: opword) }
    @inlinable @inline(__always) static func isPipelined(_ opword: UInt32) -> Bool { Bit.pipelined.isSet(in: opword) }

    /// A fresh stage holding either the double or the single result.
    @inlinable @inline(__always) static func makeLatch(_ double: Bool, _ wide: Double,
                                                   _ single: Float) -> PipeSlot {
        double ? .fresh(payload: wide.bitPattern, wide: true)
               : .fresh(payload: UInt64(single.bitPattern), wide: false)
    }

    /// The named operations above the dual-operation block (0x00–0x1F); neighbours in the
    /// opcode map share a line and count up from its first. Decoding switches on these raw
    /// codes directly: building the enum first cost a second, out-of-line switch.
    @usableFromInline enum Operation: UInt32 {
        case fmul = 0x20, fmlow, frcp, frsqr, pfmul3
        case fadd = 0x30, fsub, fix, famov, pfgtOrLe, pfeq
        case ftrunc = 0x3A
        case fxfr = 0x40
        case fiadd = 0x49
        case fisub = 0x4D
        case faddp = 0x50, faddz
        case fzchkl = 0x57
        case form = 0x5A
        case fzchks = 0x5F
    }

    @inlinable static func floatingPoint(_ cpu: inout i860Xp, _ opword: UInt32) {
        if cpu.resultExceptionTaken() { return }
        typealias Op = Operation
        switch opword & 0x7F {
        case 0x00..<0x20: cpu.dualOperation(opword)
        case Op.fmul.rawValue, Op.pfmul3.rawValue: cpu.multiply(opword)
        case Op.fmlow.rawValue: MultiplierUnit.multiplyLow(&cpu, opword)
        case Op.frcp.rawValue: MultiplierUnit.reciprocal(&cpu, opword, ofSquareRoot: false)
        case Op.frsqr.rawValue: MultiplierUnit.reciprocal(&cpu, opword, ofSquareRoot: true)
        case Op.fadd.rawValue: cpu.addOrSubtract(opword, subtracting: false)
        case Op.fsub.rawValue: cpu.addOrSubtract(opword, subtracting: true)
        case Op.fix.rawValue: AdderUnit.convertToInteger(&cpu, opword, truncating: false)
        case Op.ftrunc.rawValue: AdderUnit.convertToInteger(&cpu, opword, truncating: true)
        case Op.famov.rawValue: AdderUnit.adderMove(&cpu, opword)
        case Op.pfgtOrLe.rawValue: AdderUnit.compareOrder(&cpu, opword)
        case Op.pfeq.rawValue: AdderUnit.compareEqual(&cpu, opword)
        case Op.fxfr.rawValue: PixelOps.transferToInteger(&cpu, opword)
        case Op.fiadd.rawValue: PixelOps.integerAddOrSubtract(&cpu, opword, subtracting: false)
        case Op.fisub.rawValue: PixelOps.integerAddOrSubtract(&cpu, opword, subtracting: true)
        case Op.faddp.rawValue: PixelOps.addWithPixelMerge(&cpu, opword)
        case Op.faddz.rawValue: PixelOps.addWithZMerge(&cpu, opword)
        case Op.fzchkl.rawValue: PixelOps.zBufferCheck(&cpu, opword, sixteenBit: false)
        case Op.fzchks.rawValue: PixelOps.zBufferCheck(&cpu, opword, sixteenBit: true)
        case Op.form.rawValue: PixelOps.orWithMerge(&cpu, opword)
        default: cpu.unrecognized()
        }
    }
}
