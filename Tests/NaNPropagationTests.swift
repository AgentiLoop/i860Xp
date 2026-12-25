import Testing
@testable import i860Xp

/// The NaN a host operation hands back is fixed by RoundingKit, not left to the optimizer
/// (which may swap operands or subtract by adding a negation), so every build gives the same bits.
@Suite struct NaNPropagationTests {
    @Test func firstSignalingNaNWinsAndIsQuieted() {
        let signaling = Float(bitPattern: 0x7F80_0001), quiet = Float(bitPattern: 0xFFC0_0002)
        #expect(Float.nanResult(quiet, signaling).bitPattern == 0x7FC0_0001)
        #expect(Float.nanResult(signaling, Float(bitPattern: 0x7F80_0005)).bitPattern == 0x7FC0_0001)
    }

    @Test func firstQuietNaNWinsOtherwise() {
        let first = Float(bitPattern: 0xFFC0_0002), second = Float(bitPattern: 0x7FC0_0003)
        #expect(Float.nanResult(first, second).bitPattern == 0xFFC0_0002)
        #expect(Float.nanResult(1, second).bitPattern == 0x7FC0_0003)
        #expect(Double.nanResult(Double(bitPattern: 0xFFF8_0000_0000_0007), 2).bitPattern == 0xFFF8_0000_0000_0007)
    }

    @Test func noNaNOperandGivesTheDefaultNaN() {
        #expect(RoundingKit.nearest(Float.infinity, Float.infinity, .subtract).bitPattern == 0x7FC0_0000)
        #expect(RoundingKit.nearest(0 as Double, Double.infinity, .multiply).bitPattern == 0x7FF8_0000_0000_0000)
    }

    @Test func subtractionKeepsTheSecondOperandsSign() {
        let b = Float(bitPattern: 0x7FC0_0004)
        #expect(RoundingKit.nearest(1, b, .subtract).bitPattern == 0x7FC0_0004)
        #expect(RoundingKit.nearest(b, 1, .add).bitPattern == 0x7FC0_0004)
        #expect(RoundingKit.compute(1, b, .subtract, mode: 1).bitPattern == 0xFFC0_0004)   // directed: 1 + (-b)
    }
}
