// Floating-point exceptions: operand validity in either IEEE format, the SE/FT
// source gate, exactness from the rounding residual, result classification, the pending-status
// ledger and the owed result-exception report.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   section 7.4.1 (source exceptions, page 7-6), section 7.4.2 (result exceptions, page 7-8);
//   section 6.5 (clearing sequence, page 6-16); Chapter 3 FTE (page 3-9); Appendix D (SE and RE
//   columns).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 3, fsr SE  set when a source operand is invalid (denormal, infinity, NaN), cleared
//             when all are valid; FTE clear disables every FP trap but SE is still written.
//   Chapter 2  only normals and zeros are supported values; zero of either sign is valid (Format).
//   §7.4.1    exceptional operands fault on the instruction that starts the operation; a pipeline
//             is not advanced (flagSourceFault).
//   §7.4.2    overflow; underflow when FZ is clear; inexact when TI is set (isReportable). Reported
//             on the next FP, fst.x or pst.x instruction; fld, pfld and ixfr report only when their
//             fdest overlaps the owed result (resultExceptionTaken(overlapping:)). Result-status
//             bits are undefined until reported; RR names the result register.
//   Appendix D  SE and RE columns: which instructions test operands and which can raise results.
//   §6.4.3    conversions signal overflow only.
//   §7.9.4    status restored with st.c fsr U surfaces when its stage retires. Departure: one
//             pending status per unit, not per stage. See Documentation/Floating-point-unit.md.

@usableFromInline enum FPStatus {

    // MARK: Operands

    /// Either IEEE format an operand arrives in, judged in place: a full exponent field is an
    /// infinity or a NaN, an empty one with a fraction set is a denormal. Zero and normals pass.
    @usableFromInline enum Format {
        case single, double

        @inlinable init(isDouble: Bool) { self = isDouble ? .double : .single }

        /// Where the exponent and fraction fields sit, still in their own positions.
        @inlinable var fields: (exponent: UInt64, fraction: UInt64) {
            self == .single ? (0xFF << 23, 0x007F_FFFF) : (0x7FF << 52, 0x000F_FFFF_FFFF_FFFF)
        }

        @inlinable func rejects(_ bits: UInt64) -> Bool {
            let (exponent, fraction) = fields
            if bits & exponent == exponent { return true }
            return bits & exponent == 0 && bits & fraction != 0
        }
    }

    @inlinable @inline(__always) static func isBadInput(_ bits: UInt64, double: Bool) -> Bool {
        Format(isDouble: double).rejects(bits)
    }

    /// The source verdict on the operands an instruction reads, which the unit has already taken
    /// from the registers at the source precision, so each register is read once. True means the
    /// instruction does nothing more.
    @inlinable @inline(__always) static func operandsRejected(_ cpu: inout i860Xp, _ first: UInt64, _ second: UInt64,
                                                              double: Bool) -> Bool {
        flagSourceFault(&cpu, isBadInput(first, double: double) || isBadInput(second, double: double))
    }

    @inlinable @inline(__always) static func operandRejected(_ cpu: inout i860Xp, _ only: UInt64, double: Bool) -> Bool {
        flagSourceFault(&cpu, isBadInput(only, double: double))
    }

    /// The source gate: SE is written from the verdict, and only FTE lets an invalid operand
    /// become a trap that abandons the instruction. True means the instruction does nothing more.
    @inlinable static func flagSourceFault(_ cpu: inout i860Xp, _ invalid: Bool) -> Bool {
        FPPipes.flag(&cpu, Consts.fsrSE, invalid)
        guard invalid, cpu.c[.fsr] & Consts.fsrFTE != 0 else { return false }
        flagFault(&cpu)
        return true
    }

    // MARK: Results

    /// True when `r` equals the exact value of `x op y`. Infinities never qualify.
    @inlinable static func isExact<T: BinaryFloatingPoint>(_ x: T, _ y: T, _ operation: i860Xp.Operation,
                                                           _ r: T) -> Bool {
        if !r.isFinite { return false }
        if operation == .multiply { return r.addingProduct(-x, y).isZero }     // r - x*y, one rounding
        if operation == .divide { return (-x).addingProduct(r, y).isZero }     // r*y - x, one rounding
        let y2 = operation == .subtract ? -y : y
        let fromY = r - x                                                       // the share of r owed to y2
        return ((y2 - fromY) + (x - (r - fromY))).isZero                         // two-sum error term
    }

    /// Where a delivered result lands with respect to its own format.
    @usableFromInline enum Reach { case beyondFormat, belowNormal, inRange }

    @inlinable static func reach<T: BinaryFloatingPoint>(_ result: T, wanted: Double) -> Reach {
        if result.isInfinite { return .beyondFormat }
        // A true value that was not zero yet rounded below the smallest normal has underflowed.
        return wanted != 0 && result.magnitude < T.leastNormalMagnitude ? .belowNormal : .inRange
    }

    /// Overflow / underflow / inexact for `result` at its own width. `wanted` is the
    /// double-precision value computed first, before any narrowing.
    @inlinable static func status<T: BinaryFloatingPoint>(of result: T, wanted: Double,
                                                          exact: Bool) -> ResultFlags {
        var flags = ResultFlags()
        switch reach(result, wanted: wanted) {
        case .beyondFormat: flags.overflow = true
        case .belowNormal: flags.underflow = true
        case .inRange: break
        }
        flags.inexact = !exact || flags.overflow || flags.underflow
        return flags
    }

    /// The register a result went to: where it starts and whether it fills a pair.
    @usableFromInline struct Destination {
        @usableFromInline let first: Int
        @usableFromInline let pair: Bool

        @inlinable init(register: Int, wide: Bool) { first = register; pair = wide }
    }

    /// Records a unit's flags so that the following instruction can raise them. Nothing raised
    /// means nothing is recorded; an older entry survives.
    @inlinable @inline(__always) static func note(_ status: ResultFlags, for unit: FPPipes.Unit,
                                                  to destination: Destination, in cpu: inout i860Xp) {
        guard !status.nothingRaised else { return }
        switch unit {
        case .adder: cpu.adderFlags = status
        case .multiplier: cpu.multFlags = status
        }
        cpu.owedReg = destination.first
        cpu.owedWide = destination.pair
    }

    @inlinable @inline(__always) static func noteAdder(_ cpu: inout i860Xp, _ status: ResultFlags, into register: Int,
                                                       wide: Bool = false) {
        note(status, for: .adder, to: Destination(register: register, wide: wide), in: &cpu)
    }

    @inlinable @inline(__always) static func noteMultiplier(_ cpu: inout i860Xp, _ status: ResultFlags, into register: Int,
                                                            wide: Bool = false) {
        note(status, for: .multiplier, to: Destination(register: register, wide: wide), in: &cpu)
    }

    /// Trap-worthy? Overflow: yes. Underflow: yes when FZ is clear. Inexact: yes when TI is set.
    @inlinable @inline(__always) static func isReportable(_ cpu: inout i860Xp, _ status: ResultFlags) -> Bool {
        if status.overflow { return true }
        let fsr = cpu.c[.fsr]
        if status.underflow && fsr & Consts.fsrFZ == 0 { return true }
        return status.inexact && fsr & Consts.fsrTI != 0
    }

    // MARK: Owed result exceptions

    /// The fsr seats one unit's three flags occupy, for reading software-restored status back
    /// and for writing a report out.
    @usableFromInline struct Seats: Sendable {
        @usableFromInline let overflow: UInt32
        @usableFromInline let underflow: UInt32
        @usableFromInline let inexact: UInt32

        // Computed, not stored: a stored static is a lazily initialised global that every FP
        // instruction would reach through an addressor call; these fold to constants.
        @inlinable static var adder: Seats { Seats(overflow: Consts.fsrAO, underflow: Consts.fsrAU, inexact: Consts.fsrAI) }
        @inlinable static var multiplier: Seats { Seats(overflow: Consts.fsrMO, underflow: Consts.fsrMU, inexact: Consts.fsrMI) }

        @inlinable init(adder: Bool) { self = adder ? Self.adder : Self.multiplier }

        @inlinable init(overflow: UInt32, underflow: UInt32, inexact: UInt32) {
            self.overflow = overflow
            self.underflow = underflow
            self.inexact = inexact
        }

        @inlinable var all: UInt32 { overflow | underflow | inexact }

        @inlinable func read(_ bits: UInt32) -> ResultFlags {
            var status = ResultFlags()
            status.overflow = bits & overflow != 0
            status.underflow = bits & underflow != 0
            status.inexact = bits & inexact != 0
            return status
        }

        @inlinable func write(_ status: ResultFlags) -> UInt32 {
            var bits: UInt32 = 0
            if status.overflow { bits |= overflow }
            if status.underflow { bits |= underflow }
            if status.inexact { bits |= inexact }
            return bits
        }
    }

    /// Joins two status records flag by flag.
    @inlinable static func joined(_ one: ResultFlags, _ other: ResultFlags) -> ResultFlags {
        var both = ResultFlags()
        both.overflow = one.overflow || other.overflow
        both.underflow = one.underflow || other.underflow
        both.inexact = one.inexact || other.inexact
        return both
    }

    /// What a stage carries that was restored by software: its unit's flags, or none.
    @inlinable static func restoredResultStatus(_ bits: UInt32?, adder: Bool) -> ResultFlags {
        Seats(adder: adder).read(bits ?? 0)
    }

    /// The report `fld`, `pfld` and `ixfr` make: only a destination overlapping the registers
    /// of the result that is still owed brings the report forward; otherwise it stays owed.
    @inlinable static func resultExceptionTaken(_ cpu: inout i860Xp, overlapping destination: Range<Int>) -> Bool {
        let owed = !cpu.adderFlags.nothingRaised || !cpu.multFlags.nothingRaised
        guard owed, destination.overlaps(cpu.owedRange) else { return false }
        return resultExceptionTaken(&cpu)
    }

    /// The report every floating-point instruction and `fst`/`pst.d` begins with. Each unit's
    /// debt is its pending status joined with the status restored into the stage it is about
    /// to retire. Nothing owed, or traps off: the debt is dropped and the instruction runs.
    /// Otherwise the fsr's result bits become defined, RR naming the result register unless a
    /// restored status raised the report, and the instruction is replaced by the FT trap.
    @inlinable @inline(__always) static func resultExceptionTaken(_ cpu: inout i860Xp) -> Bool {
        // The usual case, decided in line: nothing pending and no restored status in either
        // multiplier stage that could retire next or in the adder's exit, so nothing to report.
        if cpu.adderFlags.packed | cpu.multFlags.packed == 0 && cpu.adder.exit.reloadedFlags == nil
            && cpu.multiplier.exit.reloadedFlags == nil && cpu.multiplier.middle.reloadedFlags == nil { return false }
        return owedResultException(&cpu)
    }

    /// Something is owed or restored: the full report, kept out of line.
    @inlinable @inline(never) static func owedResultException(_ cpu: inout i860Xp) -> Bool {
        if cpu.notes.companionReported { return false }
        // Traps off (FTE clear): no report is ever made, so the debt is only dropped; what follows
        // would reach the same end by building each unit's report first.
        if cpu.c[.fsr] & Consts.fsrFTE == 0 {
            cpu.adderFlags = ResultFlags()
            cpu.multFlags = ResultFlags()
            return false
        }
        let retiring = FPPipes.multiplierOutput(&cpu, stages: 3)
        if cpu.adderFlags.nothingRaised && cpu.multFlags.nothingRaised
            && cpu.adder.exit.reloadedFlags == nil && retiring.reloadedFlags == nil { return false }
        let restoredAdder = restoredResultStatus(cpu.adder.exit.reloadedFlags, adder: true)
        let restoredMultiplier = restoredResultStatus(retiring.reloadedFlags, adder: false)
        let adder = joined(cpu.adderFlags, restoredAdder)
        let multiplier = joined(cpu.multFlags, restoredMultiplier)
        guard !adder.nothingRaised || !multiplier.nothingRaised else { return false }

        let reportable = cpu.isReportable(adder) || cpu.isReportable(multiplier)
        guard reportable, cpu.c[.fsr] & Consts.fsrFTE != 0 else {
            cpu.adderFlags = ResultFlags()
            cpu.multFlags = ResultFlags()
            return false
        }

        let resultBits = Seats.adder.all | Seats.multiplier.all | Consts.fsrRR
        var fsr = cpu.c[.fsr] & ~resultBits | Seats.adder.write(adder) | Seats.multiplier.write(multiplier)
        let fromRestored = cpu.isReportable(restoredAdder) || cpu.isReportable(restoredMultiplier)
        if !fromRestored { fsr |= UInt32(cpu.owedReg) << Consts.fsrRRShift & Consts.fsrRR }
        cpu.c[.fsr] = fsr
        cpu.adderFlags = ResultFlags()
        cpu.multFlags = ResultFlags()
        flagFault(&cpu)
        return true
    }

    /// Marks the floating-point trap: FT in the psr, to be taken when the instruction ends.
    @inlinable @inline(__always) static func flagFault(_ cpu: inout i860Xp) {
        TrapUnit.raise(&cpu, Consts.psrFT)
    }
}
