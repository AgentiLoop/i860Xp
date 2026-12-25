// Adder unit: fadd/fsub with the A2 bypass, famov precision moves, fix/ftrunc to a
// 32-bit integer in a 64-bit result, and the pfgt/pfle/pfeq compares that drive psr CC.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 6: section 6.2.4 (scalar and pipelined transition), section 6.4.3 (conversions are
//   adder instructions); Appendix A (fadd, fsub, famov, fix, ftrunc, pfgt, pfle, pfeq).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  "fdest <- last stage adder result. Advance A pipeline one stage. A pipeline
//             first stage <- fsrc1 + fsrc2" (deliver, pipelined).
//   §6.2.4    a scalar operation passes through every stage; only its result is left (deliver, scalar).
//   §6.4.3    fix/pfix round as RM says, ftrunc/pftrunc toward zero; the result is 64 bits with the
//             integer in the low 32; they signal overflow only.
//   Appendix D  pfix and pftrunc are marked A and P: adder pipeline instructions.
//   §6.4.2    compares have no scalar form, advance the adder, raise no result exception but do
//             trap on invalid inputs; for pfle, CC is 0 when fsrc1 <= fsrc2 and 1 otherwise.
//   Appendix A  compares: "A pipeline first stage is undefined, but no result exception occurs".
//   §6.8.1 rules 1 and 5  a dual-mode compare owns CC for its pair (PairNotes).
//   §7.4.1    source exceptions (FPStatus.operandsRejected).

@usableFromInline enum AdderUnit {
    /// Where an adder result goes: straight into the destination with the pipe flushed, or
    /// out of A2 into the destination while the result enters the pipe.
    @inlinable @inline(__always) static func deliver(_ result: PipeSlot, to target: Int,
                                                     pipelined: Bool, _ cpu: inout i860Xp) {
        if pipelined {
            cpu.setF(target, from: cpu.adder.exit)
            FPPipes.stepAdder(&cpu, result)
        } else {
            cpu.setF(target, from: result)
            FPPipes.finishAdderScalar(&cpu, result)
        }
    }

    /// A register's raw bits at the requested width (single lives in the low 32).
    @inlinable @inline(__always) static func raw(_ cpu: inout i860Xp, _ register: Int, double: Bool) -> UInt64 {
        double ? cpu.fPair(register) : UInt64(cpu.f[register])
    }

    /// Raw bits read as a Double value in the given precision.
    @inlinable @inline(__always) static func value(_ bits: UInt64, double: Bool) -> Double {
        double ? Double(bitPattern: bits) : Double(RoundingKit.single(bits))
    }

    // MARK: fadd / fsub

    @inlinable static func addOrSubtract(_ cpu: inout i860Xp, _ opword: UInt32, subtracting: Bool) {
        // The common case: single in, single out, round to nearest, result traps off. The host's
        // Float arithmetic is the answer and no status is kept, so none of the widening runs.
        if opword & 0x180 == 0 && cpu.c[4] & (0xC | Consts.fsrFTE) == 0 {
            return addOrSubtractSingle(&cpu, opword, subtracting: subtracting)
        }
        let (s, r, p) = (i860Xp.sourceIsDouble(opword), i860Xp.resultIsDouble(opword), i860Xp.isPipelined(opword))
        // Rounding mode and FTE, read before the gate's SE write (which changes neither).
        let (mode, trapsOn) = (cpu.c.activeRounding, cpu.c.resultTrapsOn)
        // Register operands, judged by the source gate, then the ones actually used once the bypass has its say.
        let (one, two) = (i860Xp.src1(opword), i860Xp.src2(opword))
        let regs = (raw(&cpu, one, double: s), raw(&cpu, two, double: s))
        guard !FPStatus.operandsRejected(&cpu, regs.0, regs.1, double: s) else { return }
        let target = i860Xp.dest(opword)
        let op: i860Xp.Operation = subtracting ? .subtract : .add
        let tail = s ? cpu.adder.exit.value : UInt64(cpu.adder.exit.single)
        func pick(_ register: Int, _ bits: UInt64) -> UInt64 { p && FPPipes.forwards(target, to: register) ? tail : bits }
        let used = (pick(one, regs.0), pick(two, regs.1))

        var wide = 0.0
        var toSingle: Float = 0
        if s || r {
            wide = RoundingKit.compute(value(used.0, double: s), value(used.1, double: s), op, mode: mode)
            if !r { toSingle = RoundingKit.toSingle(wide, mode: mode) }
        } else {
            toSingle = RoundingKit.compute(RoundingKit.single(used.0), RoundingKit.single(used.1), op, mode: mode)
        }

        if trapsOn {
            // Status is judged on the register operands even under bypass.
            let (a, b) = (value(regs.0, double: s), value(regs.1, double: s))
            let delivered = r ? wide : Double(toSingle)
            let exact = FPStatus.isExact(a, b, op, delivered)
            let wanted = subtracting ? a - b : a + b
            cpu.noteAdder(r ? i860Xp.status(of: wide, wanted: wanted, exact: exact)
                            : i860Xp.status(of: toSingle, wanted: wanted, exact: exact),
                          into: target, wide: r)
        }
        deliver(i860Xp.makeLatch(r, wide, toSingle), to: target, pipelined: p, &cpu)
    }

    @inlinable @inline(__always) static func addOrSubtractSingle(_ cpu: inout i860Xp, _ opword: UInt32, subtracting: Bool) {
        let word = InstructionWord(opword)
        let (one, two, target) = (word.source1, word.source2, word.destination)
        let (a, b) = (cpu.f[one], cpu.f[two])
        guard !FPStatus.operandsRejected(&cpu, UInt64(a), UInt64(b), double: false) else { return }
        let pipelinedOp = opword & 0x400 != 0
        let tail = cpu.adder.exit.single
        let left = Float(bitPattern: pipelinedOp && FPPipes.forwards(target, to: one) ? tail : a)
        let right = Float(bitPattern: pipelinedOp && FPPipes.forwards(target, to: two) ? tail : b)
        let sum = RoundingKit.nearest(left, right, subtracting ? .subtract : .add)
        deliver(.fresh(payload: UInt64(sum.bitPattern), wide: false), to: target, pipelined: pipelinedOp, &cpu)
    }

    // MARK: famov

    @inlinable static func adderMove(_ cpu: inout i860Xp, _ opword: UInt32) {
        let r = i860Xp.resultIsDouble(opword)
        let bits = raw(&cpu, i860Xp.src1(opword), double: i860Xp.sourceIsDouble(opword))
        guard !FPStatus.operandRejected(&cpu, bits, double: i860Xp.sourceIsDouble(opword)) else { return }
        let result: PipeSlot
        switch (i860Xp.sourceIsDouble(opword), r) {
        case (true, true): result = .fresh(payload: bits, wide: true)
        case (true, false):
            let n = RoundingKit.toSingle(Double(bitPattern: bits), mode: cpu.c.activeRounding)
            result = .fresh(payload: UInt64(n.bitPattern), wide: false)
        case (false, true): result = .fresh(payload: Double(RoundingKit.single(bits)).bitPattern, wide: true)
        case (false, false): result = .fresh(payload: bits, wide: false)
        }
        deliver(result, to: i860Xp.dest(opword), pipelined: i860Xp.isPipelined(opword), &cpu)
    }

    // MARK: fix / ftrunc

    @inlinable static func convertToInteger(_ cpu: inout i860Xp, _ opword: UInt32, truncating: Bool) {
        let s = i860Xp.sourceIsDouble(opword)
        let bits = raw(&cpu, i860Xp.src1(opword), double: s)
        guard !FPStatus.operandRejected(&cpu, bits, double: s) else { return }
        let target = i860Xp.dest(opword)
        let source = value(bits, double: s)
        let rule: FloatingPointRoundingRule = truncating ? .towardZero : RoundingKit.ruleFor(cpu.c.activeRounding)
        let integer = RoundingKit.integer(source, rule)
        if cpu.c.resultTrapsOn {
            var status = ResultFlags()
            status.overflow = integer == 0x7FFF_FFFF || integer == 0x8000_0000
            cpu.noteAdder(status, into: target, wide: true)
        }
        // Always a double result: the integer zero-extended to 64 bits, whatever R says.
        deliver(.fresh(payload: UInt64(integer), wide: true), to: target,
                pipelined: i860Xp.isPipelined(opword), &cpu)
    }

    // MARK: pfgt / pfle / pfeq

    /// pfgt and pfle are one operation: CC is fsrc1 > fsrc2. The R bit does not select a
    /// precision here; it says what an unordered pair gives (240875-001 page 8-11): pfgt clears
    /// CC and pfle sets it.
    @inlinable static func compareOrder(_ cpu: inout i860Xp, _ opword: UInt32) {
        guard let (a, b) = comparands(&cpu, opword) else { return }
        let unordered = a.isNaN || b.isNaN
        conclude(&cpu, opword, unordered ? i860Xp.resultIsDouble(opword) : a > b)
    }

    /// pfeq: CC is fsrc1 = fsrc2, and clear for an unordered pair.
    @inlinable static func compareEqual(_ cpu: inout i860Xp, _ opword: UInt32) {
        guard let (a, b) = comparands(&cpu, opword) else { return }
        conclude(&cpu, opword, a == b)
    }

    /// Both operands, widened, which changes no comparison; nil when they fault. A source that is
    /// also fdest is the value being stored there (240875-001 page 8-3).
    @inlinable @inline(__always) static func comparands(_ cpu: inout i860Xp, _ opword: UInt32) -> (Double, Double)? {
        let wide = i860Xp.sourceIsDouble(opword)
        let (target, leaving) = (i860Xp.dest(opword), cpu.adder.exit)
        func operand(_ register: Int) -> UInt64 {
            guard FPPipes.forwards(target, to: register) else { return raw(&cpu, register, double: wide) }
            return wide ? leaving.value : UInt64(leaving.single)
        }
        let (a, b) = (operand(i860Xp.src1(opword)), operand(i860Xp.src2(opword)))
        guard !FPStatus.operandsRejected(&cpu, a, b, double: wide) else { return nil }
        return (value(a, double: wide), value(b, double: wide))
    }

    @inlinable @inline(__always) static func conclude(_ cpu: inout i860Xp, _ opword: UInt32, _ verdict: Bool) {
        // §6.8.1 rules 1 and 5: in a pair CC changes only once the core half has ended.
        if cpu.mode.dual { cpu.notes.compareCC = verdict } else { cpu.setPSR(Consts.psrCC, verdict) }
        // The first stage is left undefined by the manual. It gets what a scalar operation leaves
        // in the stages §6.2.4 calls undefined: an empty one.
        deliver(PipeSlot(), to: i860Xp.dest(opword), pipelined: true, &cpu)
    }
}
