// Register-file write rules (hard-wired r0, f0, f1), double-register pairs at the f31
// edge, and the psr/epsr flag setters.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 3 (r0, f0, f1 hard-wired); section 2.4 (double real in an even/odd register pair).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   §2.4      a double: bits 31..0 in the even register, 63..32 in the next odd one (fPair).
//   Appendix A  OF in epsr and CC in psr as each instruction defines them.
//   §6.8.1 rule 5  a core CC write beside a dual-mode pfgt/pfle/pfeq loses to the compare (setCC).
//   r0, f0 and f1 read zero (the invariant Documentation/Verification.md fuzzes).

extension i860Xp {
    // MARK: general registers — r0, f0 and f1 are hard-wired zero

    @inlinable @inline(__always) mutating func setR(_ index: Int, _ value: UInt32) {
        if index >= 1 { r[index] = value }
    }

    @inlinable @inline(__always) mutating func setFS(_ index: Int, _ value: UInt32) {
        if index >= 2 { f[index] = value }
    }

    // MARK: double pairs — fN low, fN+1 high; nothing exists above f31

    @inlinable @inline(__always) mutating func fPair(_ index: Int) -> UInt64 {
        let upper: UInt64 = index < 31 ? UInt64(f[index + 1]) : 0
        return upper << 32 | UInt64(f[index])
    }

    @inlinable @inline(__always) mutating func setFPair(_ index: Int, _ value: UInt64) {
        guard index >= 2 else { return }
        f[index] = UInt32(truncatingIfNeeded: value)
        if index < 31 { f[index + 1] = UInt32(truncatingIfNeeded: value >> 32) }
    }

    // MARK: status flags

    @inlinable @inline(__always) func psr(_ bit: UInt32) -> Bool { c[1] & bit != 0 }

    @inlinable @inline(__always) mutating func setPSR(_ bit: UInt32, _ on: Bool) {
        c[1] = on ? c[1] | bit : c[1] & ~bit
    }

    @inlinable @inline(__always) mutating func setOF(_ on: Bool) {
        c[5] = on ? c[5] | Consts.epsrOF : c[5] & ~Consts.epsrOF
    }

    /// A core instruction's CC. A compare in the same dual pair is written later and so prevails.
    @inlinable @inline(__always) mutating func setCC(_ on: Bool) { setPSR(Consts.psrCC, on) }
}
