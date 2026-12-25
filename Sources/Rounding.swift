// I860 rounding: directed modes rebuilt on top of the host's round-to-nearest using
// the sign of the exact error, double→single narrowing and float→int32 conversion.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 3 fsr RM field (bits 3..2); Appendix A (fix, ftrunc).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 3, fsr RM (bits 3..2)  0 nearest, 1 down, 2 up, 3 toward zero.
//   §6.4.3    fix/pfix round as RM says, ftrunc/pftrunc toward zero.
// How directed modes are rebuilt from the host's round-to-nearest is this package's technique.

/// A host float whose NaN result is fixed here instead of left to the optimizer, which may
/// swap the operands of an addition or a product and turn a subtraction into the addition of
/// a negated operand; either changes which NaN, or its sign, comes back. The rule is the one
/// the host's own instructions follow (Arm Architecture Reference Manual, FPProcessNaNs with
/// the default NaN): a signalling NaN operand wins, the first before the second, quieted; else
/// a quiet NaN operand, the first before the second; else (no operand is a NaN) the default NaN,
/// positive with the top fraction bit set. Native traces run the host's instructions, so the
/// two agree bit for bit.
@usableFromInline protocol HostFloat: BinaryFloatingPoint {
    static func nanResult(_ first: Self, _ second: Self) -> Self
}

extension Float: HostFloat {
    @inlinable @usableFromInline static func nanResult(_ first: Float, _ second: Float) -> Float {
        let (x, y) = (first.bitPattern, second.bitPattern)
        let quiet: UInt32 = 0x0040_0000
        func isNaN(_ bits: UInt32) -> Bool { bits & 0x7FFF_FFFF > 0x7F80_0000 }
        if isNaN(x) && x & quiet == 0 { return Float(bitPattern: x | quiet) }
        if isNaN(y) && y & quiet == 0 { return Float(bitPattern: y | quiet) }
        if isNaN(x) { return first }
        if isNaN(y) { return second }
        return Float(bitPattern: 0x7FC0_0000)
    }
}

extension Double: HostFloat {
    @inlinable @usableFromInline static func nanResult(_ first: Double, _ second: Double) -> Double {
        let (x, y) = (first.bitPattern, second.bitPattern)
        let quiet: UInt64 = 0x0008_0000_0000_0000
        func isNaN(_ bits: UInt64) -> Bool { bits & 0x7FFF_FFFF_FFFF_FFFF > 0x7FF0_0000_0000_0000 }
        if isNaN(x) && x & quiet == 0 { return Double(bitPattern: x | quiet) }
        if isNaN(y) && y & quiet == 0 { return Double(bitPattern: y | quiet) }
        if isNaN(x) { return first }
        if isNaN(y) { return second }
        return Double(bitPattern: 0x7FF8_0000_0000_0000)
    }
}

@usableFromInline struct RoundingKit {
    /// The four rounded operations, numbered in the order the hardware units list them.
    @usableFromInline enum Operation: UInt8, Sendable {
        case add = 0, subtract = 1, multiply = 2, divide = 3
    }

    /// fsr RM, bits 3..2, as a type.
    @usableFromInline enum Mode: UInt32 {
        case nearest = 0, down = 1, up = 2, chop = 3

        @inlinable init(_ field: UInt32) {
            switch field & 3 {
            case 0: self = .nearest
            case 1: self = .down
            case 2: self = .up
            default: self = .chop
            }
        }

        @inlinable var integerRule: FloatingPointRoundingRule {
            switch self {
            case .nearest: .toNearestOrEven
            case .down: .down
            case .up: .up
            case .chop: .towardZero
            }
        }

        /// Which neighbour of `nearest` the mode wants when the exact value lies `side` of it.
        @inlinable func adjust<T: BinaryFloatingPoint>(_ nearest: T, side: Int) -> T {
            switch self {
            case .nearest: return nearest
            case .down: return side < 0 ? nearest.nextDown : nearest
            case .up: return side > 0 ? nearest.nextUp : nearest
            case .chop: return (nearest > 0 ? Mode.down : Mode.up).adjust(nearest, side: side)
            }
        }
    }

    /// The low 32 bits of a raw register pattern read as a single.
    @inlinable @inline(__always) static func single(_ raw: UInt64) -> Float {
        Float(bitPattern: UInt32(truncatingIfNeeded: raw))
    }

    /// -1, 0 or +1; NaN counts as 0.
    @inlinable @inline(__always) static func sign<T: BinaryFloatingPoint>(_ value: T) -> Int {
        value > 0 ? 1 : (value < 0 ? -1 : 0)
    }

    @inlinable static func directed<T: BinaryFloatingPoint>(_ nearest: T, errorSign: Int, mode: UInt32) -> T {
        guard nearest.isFinite, errorSign != 0 else { return nearest }
        return Mode(mode).adjust(nearest, side: errorSign)
    }

    // MARK: arithmetic — nearest result plus the sign of what rounding threw away

    /// Round-to-nearest is the host's own rounding, so that case is decided in line with one host
    /// operation; only the directed modes pay for the residue and the neighbour step.
    @inlinable @inline(__always) static func compute<T: HostFloat>(_ a: T, _ b: T,
                                                                   _ operation: Operation,
                                                                   mode: UInt32) -> T {
        guard mode & 3 != 0 else { return nearest(a, b, operation) }
        return computeDirected(a, b, operation, mode: mode)
    }

    @inlinable @inline(__always) static func nearest<T: HostFloat>(_ a: T, _ b: T, _ operation: Operation) -> T {
        let result: T
        switch operation {
        case .add: result = a + b
        case .subtract: result = a - b
        case .multiply: result = a * b
        case .divide: result = a / b
        }
        return result.isNaN ? T.nanResult(a, b) : result
    }

    @inlinable static func computeDirected<T: HostFloat>(_ a: T, _ b: T, _ operation: Operation,
                                                          mode: UInt32) -> T {
        let (rounded, lost) = nearestWithResidue(a, b, operation, wantResidue: true)
        // A directed subtraction adds the negated operand, as native traces do, so a NaN
        // second operand arrives with its sign flipped.
        return rounded.isNaN ? T.nanResult(a, operation == .subtract ? -b : b)
                             : directed(rounded, errorSign: lost, mode: mode)
    }

    /// The host's nearest result and, if asked and meaningful, the sign of (exact − nearest).
    @inlinable static func nearestWithResidue<T: BinaryFloatingPoint>(_ a: T, _ b: T, _ operation: Operation,
                                                                      wantResidue: Bool) -> (T, Int) {
        switch operation {
        case .add, .subtract:
            let addend = operation == .subtract ? -b : b
            let total = a + addend
            guard wantResidue, total.isFinite else { return (total, 0) }
            // Knuth's two-sum: the exact error of a floating addition.
            let fromAddend = total - a
            let residue = (a - (total - fromAddend)) + (addend - fromAddend)
            return (total, sign(residue))
        case .multiply:
            let product = a * b
            return (product, wantResidue ? sign((-product).addingProduct(a, b)) : 0)
        case .divide:
            let quotient = a / b
            guard wantResidue, quotient.isFinite, b.isFinite else { return (quotient, 0) }
            let remainder = a.addingProduct(-quotient, b)
            return (quotient, sign(remainder) * sign(b))
        }
    }

    // MARK: conversions

    @inlinable static func toSingle(_ value: Double, mode: UInt32) -> Float {
        let single = Float(value)
        guard mode & 3 != 0, single.isFinite else { return single }
        return directed(single, errorSign: sign(value - Double(single)), mode: mode)
    }

    /// Saturating conversion to a 32-bit two's-complement integer; NaN saturates high.
    @inlinable static func integer(_ value: Double, _ rule: FloatingPointRoundingRule) -> UInt32 {
        let limit = 0x1p31
        switch value.rounded(rule) {
        case let n where n.isNaN || n >= limit: return 0x7FFF_FFFF
        case let n where n < -limit: return 0x8000_0000
        case let n: return UInt32(truncatingIfNeeded: Int64(n))
        }
    }

    @inlinable static func ruleFor(_ mode: UInt32) -> FloatingPointRoundingRule {
        Mode(mode).integerRule
    }
}
