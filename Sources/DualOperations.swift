// Dual arithmetic, derived from Intel 240329-003 §6.5, Table 6-2 (pp. 6-14–6-17).
// Each arithmetic input is selected separately; no row object or encoded port table is used.
// Inputs and retiring stages are captured before any architectural write (§6.5).
// §7.4.1 requires classification of all four resolved inputs, except a masked
// dual range result retained in T at its original precision.

@usableFromInline enum DualOps {

    /// §6.5: single values keep their exponent bias, with zero padding in the holding register.
    @inlinable static func widenSingleSpecial(_ single: UInt32) -> UInt64 {
        UInt64(single & 0x8000_0000) << 32 | UInt64(single & 0x7FFF_FFFF) << 29
    }

    @inlinable static func specialInput(_ bits: UInt64, wide: Bool) -> UInt64 {
        guard !wide else { return bits }
        return bits >> 32 & 0x8000_0000 | bits >> 29 & 0x7FFF_FFFF
    }

    @inlinable static func dualOperation(_ cpu: inout i860Xp, _ opword: UInt32) {
        let s = i860Xp.sourceIsDouble(opword)
        let r = i860Xp.resultIsDouble(opword)
        let dpc = opword & 15
        // Table 6-2 reserves DPC 15 of pfmam and pfmsm: like every reserved encoding here, it traps.
        if dpc == 15 && !i860Xp.isPipelined(opword) { return cpu.unrecognized() }
        let target = i860Xp.dest(opword)
        let first = i860Xp.src1(opword)
        let second = i860Xp.src2(opword)
        let rawFirst = cpu.fPair(first)
        let rawSecond = cpu.fPair(second)
        let retiringM = FPPipes.multiplierOutput(&cpu, stages: s ? 2 : 3)
        let retiringA = cpu.adder.exit
        let adderFamily = i860Xp.isPipelined(opword)
        let retiring = adderFamily ? retiringA : retiringM

        // Destination bypass applies to A-op1/A-op2 and M-op2, not M-op1 or K loads.
        let forwardFirst = FPPipes.forwards(target, to: first)
        let forwardSecond = FPPipes.forwards(target, to: second)
        let addFirst = forwardFirst ? (r ? retiring.value : UInt64(retiring.single)) : rawFirst
        let addSecond = forwardSecond ? (r ? retiring.value : UInt64(retiring.single)) : rawSecond
        let multiplySecond = forwardSecond ? (s ? retiring.value : UInt64(retiring.single)) : rawSecond

        let m1: UInt64
        switch dpc {
        case 0...3, 8, 10: m1 = specialInput(cpu.kr, wide: s)
        case 4...7, 12, 14: m1 = specialInput(cpu.ki, wide: s)
        default: m1 = rawFirst
        }
        let m2: UInt64
        switch dpc {
        case 8, 10, 12, 14: m2 = adderFamily ? retiringA.value : retiringM.value
        default: m2 = multiplySecond
        }
        let a1: UInt64
        switch dpc {
        case 1, 3, 5, 7, 11, 13, 15: a1 = specialInput(cpu.t, wide: r)
        case 9: a1 = adderFamily ? retiringA.value : retiringM.value
        default: a1 = addFirst
        }
        let a2: UInt64
        if adderFamily {
            switch dpc {
            case 8, 10, 12, 14: a2 = addSecond
            case 2, 3, 6, 7, 11, 15: a2 = retiringA.value
            default: a2 = retiringM.value
            }
        } else {
            switch dpc {
            case 8, 10, 12, 14: a2 = addSecond
            default: a2 = retiringM.value
            }
        }
        // Only the T input at its recorded precision gets the §7.4.1 exemption.
        let readsT = [1, 3, 5, 7, 11, 13, 15].contains(dpc)
        let exemptT = readsT && cpu.tMaskedPrecision == r
        let invalid = i860Xp.isBadInput(m1, double: s) || i860Xp.isBadInput(m2, double: s)
            || (!exemptT && i860Xp.isBadInput(a1, double: r)) || i860Xp.isBadInput(a2, double: r)
        if cpu.flagSourceFault(invalid) { return }

        let mode = cpu.c.activeRounding
        let subtracting = opword & 0x10 != 0
        var product = multiply(m1, m2, source: s, result: r, mode: mode)
        let sum = r
            ? i860Xp.makeLatch(true, RoundingKit.compute(Double(bitPattern: a1), Double(bitPattern: a2), subtracting ? .subtract : .add, mode: mode), 0)
            : i860Xp.makeLatch(false, 0, RoundingKit.compute(RoundingKit.single(a1), RoundingKit.single(a2), subtracting ? .subtract : .add, mode: mode))

        if cpu.c.resultTrapsOn {
            let (l, m) = (AdderUnit.value(m1, double: s), AdderUnit.value(m2, double: s))
            let (x, y) = (AdderUnit.value(a1, double: r), AdderUnit.value(a2, double: r))
            FPStatus.noteMultiplier(&cpu, status(of: product, l, m, .multiply, wanted: l * m), into: target, wide: r)
            FPStatus.noteAdder(&cpu, status(of: sum, x, y, subtracting ? .subtract : .add, wanted: subtracting ? x - y : x + y),
                               into: target, wide: r)
        } else {
            // §7.4.1: with traps masked, valid operands can still leave "an invalid result", which
            // T then carries.
            product.maskedRangeResult = i860Xp.isBadInput(product.value, double: r)
                && !i860Xp.isBadInput(m1, double: s) && !i860Xp.isBadInput(m2, double: s)
        }

        // §6.5: fdest <- last stage; advance A and M. The holding registers take values captured above.
        cpu.setF(target, from: retiring)
        FPPipes.stepAdder(&cpu, sum)
        FPPipes.advanceMultiplier(&cpu, product, stages: s ? 2 : 3)
        // Table 6-2, K load: the odd rows that use a K register, into the one they use.
        if dpc < 8 && dpc & 1 != 0 {
            let constant = s ? rawFirst : widenSingleSpecial(UInt32(truncatingIfNeeded: rawFirst))
            if dpc < 4 { cpu.kr = constant } else { cpu.ki = constant }
        }
        // T load.
        switch dpc {
        case 2, 3, 6, 7, 8, 11, 12:
            cpu.t = retiringM.double ? retiringM.value : widenSingleSpecial(retiringM.single)
            cpu.tMaskedPrecision = retiringM.maskedRangeResult ? retiringM.double : nil
        default: break
        }
    }

    /// The result exceptions of one of the two operations, judged as for a single one.
    @inlinable static func status(of slot: PipeSlot, _ a: Double, _ b: Double, _ operation: i860Xp.Operation,
                                  wanted: Double) -> ResultFlags {
        if slot.double {
            let result = Double(bitPattern: slot.value)
            return i860Xp.status(of: result, wanted: wanted, exact: FPStatus.isExact(a, b, operation, result))
        }
        let result = Float(bitPattern: slot.single)
        return i860Xp.status(of: result, wanted: wanted, exact: FPStatus.isExact(a, b, operation, Double(result)))
    }

    @inlinable static func multiply(_ a: UInt64, _ b: UInt64, source s: Bool, result r: Bool, mode: UInt32) -> PipeSlot {
        switch (s, r) {
        case (true, _):
            let wide = RoundingKit.compute(Double(bitPattern: a), Double(bitPattern: b), .multiply, mode: mode)
            return i860Xp.makeLatch(r, wide, r ? 0 : RoundingKit.toSingle(wide, mode: mode))
        case (false, true):
            return i860Xp.makeLatch(true, RoundingKit.compute(Double(RoundingKit.single(a)), Double(RoundingKit.single(b)),
                                                          .multiply, mode: mode), 0)
        case (false, false):
            return i860Xp.makeLatch(false, 0, RoundingKit.compute(RoundingKit.single(a), RoundingKit.single(b),
                                                              .multiply, mode: mode))
        }
    }
}
