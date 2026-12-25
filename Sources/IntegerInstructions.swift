// Core-unit integer operand fetch, logical operations, add/subtract with the OF/CC
// rules and the four shifts (shl, shr, shra, shrd).
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix A (the core-unit operand rules, add/subtract OF and CC rules, shl, shr, shra, shrd).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  operands src1 (register or 16-bit constant, bit 26) and src2.
//   Appendix A  addu: OF and CC <- bit 31 carry; subu: OF <- NOT carry, CC set if src2 <= src1
//             (unsigned); adds: OF <- bit 31 carry != bit 30 carry, CC set if src2 < -src1;
//             subs: same OF, CC set if src2 > src1 (signed, computed in 64 bits).
//   Appendix A  the logical operations set CC from a zero result and leave OF.
//   Appendix A  shr: "SC (in psr) <- src1"; shrd: low 32 bits of src1:src2 shifted right by SC.
//   §5.8      shift counts are taken modulo 32.
//   Appendix D  the CC column: exactly these arithmetic and logical instructions (and the compares).
// See Documentation/Core-unit-instructions.md.

@usableFromInline enum IntegerOps {
    /// Bit 26 of a REG-format word: the first source is the 16-bit constant, not a register.
    @inlinable @inline(__always) static func usesConstant(_ opword: UInt32) -> Bool { opword & 0x0400_0000 != 0 }

    // MARK: operands

    @inlinable @inline(__always) static func leftOperand(_ cpu: inout i860Xp, _ opword: UInt32) -> UInt32 {
        usesConstant(opword) ? InstructionWord(opword).immediate : cpu.r[InstructionWord(opword).source1]
    }

    @inlinable @inline(__always) static func rightOperand(_ cpu: inout i860Xp, _ opword: UInt32) -> UInt32 {
        cpu.r[InstructionWord(opword).source2]
    }
    // MARK: retirement helpers

    /// Where an integer result goes, together with whichever flags the operation defines.
    @usableFromInline struct Outcome {
        @usableFromInline var value: UInt32
        @usableFromInline var carryOrCondition: Bool?
        @usableFromInline var overflow: Bool?

        @inlinable init(_ value: UInt32, cc: Bool? = nil, of: Bool? = nil) {
            self.value = value; carryOrCondition = cc; overflow = of
        }

        @inlinable func retire(into cpu: inout i860Xp, _ opword: UInt32) {
            if let of = overflow { cpu.setOF(of) }
            if let cc = carryOrCondition { cpu.setCC(cc) }
            cpu.setR(InstructionWord(opword).destination, value)
        }
    }

    @inlinable @inline(__always) static func operands(_ cpu: inout i860Xp, _ opword: UInt32) -> (a: UInt32, b: UInt32) {
        (leftOperand(&cpu, opword), rightOperand(&cpu, opword))
    }

    @inlinable @inline(__always) static func count(_ shift: UInt32) -> UInt32 { shift & 31 }

    // MARK: logical — CC reports a zero result, OF is left alone

    @inlinable @inline(__always) static func logic(_ cpu: inout i860Xp, _ opword: UInt32, _ result: UInt32) {
        Outcome(result, cc: result == 0).retire(into: &cpu, opword)
    }

    // MARK: arithmetic

    @inlinable @inline(__always) static func addUnsigned(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let (sum, carried) = a.addingReportingOverflow(b)
        Outcome(sum, cc: carried, of: carried).retire(into: &cpu, opword)
    }

    @inlinable @inline(__always) static func subtractUnsigned(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let borrowed = b > a
        Outcome(a &- b, cc: !borrowed, of: borrowed).retire(into: &cpu, opword)
    }

    @inlinable @inline(__always) static func addSigned(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let (wide1, wide2) = (Int64(Int32(bitPattern: a)), Int64(Int32(bitPattern: b)))
        let exact = wide1 + wide2
        Outcome(a &+ b, cc: wide2 < -wide1, of: exact != Int64(Int32(truncatingIfNeeded: exact)))
            .retire(into: &cpu, opword)
    }

    @inlinable @inline(__always) static func subtractSigned(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let (wide1, wide2) = (Int64(Int32(bitPattern: a)), Int64(Int32(bitPattern: b)))
        let exact = wide1 - wide2
        Outcome(a &- b, cc: wide2 > wide1, of: exact != Int64(Int32(truncatingIfNeeded: exact)))
            .retire(into: &cpu, opword)
    }

    // MARK: shifts — counts are modulo 32

    @inlinable @inline(__always) static func shiftLeft(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        Outcome(b << count(a)).retire(into: &cpu, opword)
    }

    /// The only shift that remembers its count, in psr SC, for a later shrd.
    @inlinable @inline(__always) static func shiftRight(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        let n = count(a)
        cpu.c[.psr] = cpu.c[.psr] & ~Consts.psrSC | n << Consts.psrSCShift
        Outcome(b >> n).retire(into: &cpu, opword)
    }

    @inlinable @inline(__always) static func shiftRightArithmetic(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (a, b) = operands(&cpu, opword)
        Outcome(UInt32(bitPattern: Int32(bitPattern: b) >> count(a))).retire(into: &cpu, opword)
    }

    /// Funnel shift right of the 64-bit pair r[src1]:r[src2] by the remembered SC.
    @inlinable @inline(__always) static func shiftRightDouble(_ cpu: inout i860Xp, _ opword: UInt32) {
        let n = UInt64((cpu.c[.psr] & Consts.psrSC) >> Consts.psrSCShift)
        let joined = UInt64(cpu.r[InstructionWord(opword).source1]) << 32 | UInt64(rightOperand(&cpu, opword))
        Outcome(UInt32(truncatingIfNeeded: joined >> n)).retire(into: &cpu, opword)
    }
}
