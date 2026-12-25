// Multiplier unit: fmul/pfmul/pfmul3.dd with the 2- or 3-stage pipe and src2 bypass,
// fmlow.dd's 53-bit low product with the renormalising bit, and the host-arithmetic frcp/frsqr
// approximations.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 6: section 6.3.2 (fmlow); Appendix A (fmul, pfmul, pfmul3.dd, fmlow.dd, frcp, frsqr).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 6  the multiplier has three stages for single sources and two for double; pfmul3.dd
//             asks for three with doubles (depth).
//   §6.2.4    a scalar multiply leaves only its own result in the pipe (scalarMultiplier).
//   §6.3.2    fmlow: low 53 bits of the significand product, bit 53 the product's top bit; the
//             low 32 bits equal an integer multiply's; no source or result traps.
//   §6.3.3    frcp approximates 1/x; frsqr approximates 1/√x, absolute mantissa error < 2^-7.
//             Host arithmetic is policy; finite tests do not prove an all-input error bound.
//   §7.4.1    source exceptions; frcp/frsqr of zero also fault.

@usableFromInline enum MultiplierUnit {
    // MARK: fmul / pfmul / pfmul3.dd

    /// The operand pair a multiply sees, as raw patterns at the source width.
    @usableFromInline struct Factors {
        @usableFromInline var left: UInt64
        @usableFromInline var right: UInt64

        @inlinable init(left: UInt64, right: UInt64) { self.left = left; self.right = right }

        /// Both factors as Doubles, read in the given source precision.
        @inlinable func widened(double: Bool) -> (Double, Double) {
            double ? (Double(bitPattern: left), Double(bitPattern: right))
                   : (Double(RoundingKit.single(left)), Double(RoundingKit.single(right)))
        }
    }

    @inlinable @inline(__always) static func read(_ cpu: inout i860Xp, _ register: Int, double: Bool) -> UInt64 {
        double ? cpu.fPair(register) : UInt64(cpu.f[register])
    }

    @inlinable @inline(__always) static func multiplySingle(_ cpu: inout i860Xp, _ opword: UInt32) {
        let word = InstructionWord(opword)
        let (one, two, target) = (word.source1, word.source2, word.destination)
        let (a, b) = (cpu.f[one], cpu.f[two])
        guard !FPStatus.operandsRejected(&cpu, UInt64(a), UInt64(b), double: false) else { return }
        let pipelinedOp = opword & 0x400 != 0
        let retiring = FPPipes.multiplierOutput(&cpu, stages: 3)
        let right = pipelinedOp && FPPipes.forwards(target, to: two) ? retiring.single : b
        let product = RoundingKit.nearest(Float(bitPattern: a), Float(bitPattern: right), .multiply)
        let result = PipeSlot.fresh(payload: UInt64(product.bitPattern), wide: false)
        if pipelinedOp {
            cpu.setF(target, from: retiring)
            FPPipes.advanceMultiplier(&cpu, result, stages: 3)
        } else {
            cpu.setF(target, from: result)
            FPPipes.scalarMultiplier(&cpu, result, stages: 3)
        }
    }

    @inlinable static func multiply(_ cpu: inout i860Xp, _ opword: UInt32) {
        // Single in, single out, round to nearest, result traps off: the host's Float product is
        // the answer and no status is kept (always the three-stage pipe at single precision).
        if opword & 0x180 == 0 && cpu.c[4] & (0xC | Consts.fsrFTE) == 0 {
            return multiplySingle(&cpu, opword)
        }
        let (sDouble, rDouble, pipelinedOp) = (i860Xp.sourceIsDouble(opword), i860Xp.resultIsDouble(opword), i860Xp.isPipelined(opword))
        let (one, two, target) = (i860Xp.src1(opword), i860Xp.src2(opword), i860Xp.dest(opword))
        // Rounding mode and FTE, read before the gate's SE write (which changes neither).
        let (mode, trapsOn) = (cpu.c.activeRounding, cpu.c.resultTrapsOn)
        let registers = Factors(left: read(&cpu, one, double: sDouble), right: read(&cpu, two, double: sDouble))
        guard !FPStatus.operandsRejected(&cpu, registers.left, registers.right, double: sDouble) else { return }
        let depth = sDouble && opword & 4 == 0 ? 2 : 3
        let retiring = FPPipes.multiplierOutput(&cpu, stages: depth)

        // Only src2 is ever fed back from the retiring stage.
        var used = registers
        if pipelinedOp && FPPipes.forwards(target, to: two) {
            used.right = sDouble ? retiring.value : UInt64(retiring.single)
        }

        var wide = 0.0
        var toSingle: Float = 0
        switch (sDouble, rDouble) {
        case (true, _):
            let (l, r) = used.widened(double: true)
            wide = RoundingKit.compute(l, r, .multiply, mode: mode)
            if !rDouble { toSingle = RoundingKit.toSingle(wide, mode: mode) }
        case (false, true):
            let (l, r) = used.widened(double: false)
            wide = RoundingKit.compute(l, r, .multiply, mode: mode)
        case (false, false):
            toSingle = RoundingKit.compute(RoundingKit.single(used.left), RoundingKit.single(used.right),
                                         .multiply, mode: mode)
        }

        if trapsOn {
            // Status is judged on the register operands even under bypass.
            let (l, r) = registers.widened(double: sDouble)
            let delivered = rDouble ? wide : Double(toSingle)
            let exact = FPStatus.isExact(l, r, .multiply, delivered)
            let status = rDouble ? i860Xp.status(of: wide, wanted: l * r, exact: exact)
                                 : i860Xp.status(of: toSingle, wanted: l * r, exact: exact)
            FPStatus.noteMultiplier(&cpu, status, into: target, wide: rDouble)
        }

        let product = i860Xp.makeLatch(rDouble, wide, toSingle)
        if pipelinedOp {
            cpu.setF(target, from: retiring)
            FPPipes.advanceMultiplier(&cpu, product, stages: depth)
        } else {
            cpu.setF(target, from: product)
            FPPipes.scalarMultiplier(&cpu, product, stages: depth)
        }
    }

    /// The multiplier's scalar-only instructions pass through its pipeline like any other scalar
    /// operation, so unstored results in it are lost (§6.2.4).
    @inlinable @inline(__always) static func deliverScalar(_ cpu: inout i860Xp, _ result: PipeSlot, to target: Int, doubleSource: Bool) {
        cpu.setF(target, from: result)
        FPPipes.scalarMultiplier(&cpu, result, stages: doubleSource ? 2 : 3)
    }

    // MARK: fmlow.dd

    /// Fraction field of a double with its hidden 1 restored (53 bits).
    @inlinable @inline(__always) static func mantissaField(_ bits: UInt64) -> UInt64 {
        bits & 0x000F_FFFF_FFFF_FFFF | 1 << 52
    }

    /// Low 53 bits of the 106-bit significand product, with the product's top bit (105) in bit 53.
    @inlinable static func multiplyLow(_ cpu: inout i860Xp, _ opword: UInt32) {
        let (high, low) = mantissaField(cpu.fPair(i860Xp.src1(opword)))
            .multipliedFullWidth(by: mantissaField(cpu.fPair(i860Xp.src2(opword))))
        let carry = high >> 41 & 1
        deliverScalar(&cpu, .fresh(payload: low & 0x001F_FFFF_FFFF_FFFF | carry << 53, wide: true),
                      to: i860Xp.dest(opword), doubleSource: true)
    }

    // MARK: frcp / frsqr

    /// Host division, preceded by a separately rounded square root for frsqr.
    /// Finite sample checks do not prove correct rounding or the error bound for every input.
    /// Nil for zero or a negative square-root operand (source exceptions of §7.4.1).
    @inlinable static func approximation(double raw: UInt64, root: Bool, mode: UInt32) -> Double? {
        guard raw & ~(1 << 63) != 0, !(root && raw >> 63 != 0) else { return nil }
        let operand = Double(bitPattern: raw)
        return RoundingKit.compute(1, root ? operand.squareRoot() : operand, .divide, mode: mode)
    }

    @inlinable static func approximation(single raw: UInt64, root: Bool, mode: UInt32) -> Float? {
        guard raw & ~(1 << 31) != 0, !(root && raw >> 31 & 1 != 0) else { return nil }
        let operand = RoundingKit.single(raw)
        return RoundingKit.compute(1, root ? operand.squareRoot() : operand, .divide, mode: mode)
    }

    @inlinable static func reciprocal(_ cpu: inout i860Xp, _ opword: UInt32, ofSquareRoot root: Bool) {
        let sDouble = i860Xp.sourceIsDouble(opword)
        let operand = read(&cpu, i860Xp.src2(opword), double: sDouble)
        guard !FPStatus.operandRejected(&cpu, operand, double: sDouble) else { return }
        let (target, rDouble, mode) = (i860Xp.dest(opword), i860Xp.resultIsDouble(opword), cpu.c.activeRounding)

        if sDouble {
            guard let q = approximation(double: operand, root: root, mode: mode) else {
                _ = cpu.flagSourceFault(true)
                return
            }
            deliverScalar(&cpu, i860Xp.makeLatch(rDouble, q, rDouble ? 0 : RoundingKit.toSingle(q, mode: mode)), to: target, doubleSource: true)
        } else {
            guard let q = approximation(single: operand, root: root, mode: mode) else {
                _ = cpu.flagSourceFault(true)
                return
            }
            deliverScalar(&cpu, i860Xp.makeLatch(rDouble, Double(q), q), to: target, doubleSource: false)
        }
    }
}
