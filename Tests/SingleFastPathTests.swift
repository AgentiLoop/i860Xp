import Testing
@testable import i860Xp

/// fadd/fsub/fmul at single precision, round to nearest and FTE clear take a short path. Turning
/// FTE on sends the same instruction down the general path, which then only adds the status it
/// keeps for later; registers, pipes and the fsr apart from FTE must come out the same.
@Suite struct SingleFastPathTests {
    @Test func shortPathMatchesTheGeneralOne() {
        var random: UInt64 = 0x860_5F1
        func next() -> UInt32 {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: random >> 32)
        }
        /// Finite, normal or zero singles (bad inputs trap once FTE is on, so they stay out).
        func operand() -> UInt32 {
            let bits = next()
            let exponent = bits >> 23 & 0xFF
            return exponent == 0 ? bits & 0x8000_0000 : exponent == 0xFF ? bits ^ 0x4000_0000 : bits
        }
        let operations: [UInt32] = [0x30, 0x31, 0x20, 0x24]   // fadd, fsub, fmul, pfmul3 encoding
        for _ in 0..<20_000 {
            var fast = i860Xp()
            fast.reset()
            for index in 2..<32 { fast[f: index] = operand() }
            // Warm the pipes with earlier results.
            for stage in 0..<3 {
                fast.adder.advance(taking: .fresh(payload: UInt64(operand()), wide: false))
                fast.multiplier.advance(taking: .fresh(payload: UInt64(operand()), wide: false), stages: 3)
                _ = stage
            }
            let opword = 0x12 << 26 | next() & 0x03FF_0000 | next() & 0xF800 | (next() & 1) << 10
                | operations[Int(next() % 4)] & 0x7F
            var general = fast
            general[.fsr] |= Consts.fsrFTE
            FPDispatch.floatingPoint(&fast, opword)
            FPDispatch.floatingPoint(&general, opword)
            general[.fsr] &= ~Consts.fsrFTE
            let word = "0x\(String(opword, radix: 16))"
            #expect(fast.f.sameBits(as: general.f), "\(word)")
            #expect(fast.adder == general.adder && fast.multiplier == general.multiplier, "\(word)")
            #expect(fast[.fsr] == general[.fsr] && fast[.psr] == general[.psr], "\(word)")
        }
    }
}
