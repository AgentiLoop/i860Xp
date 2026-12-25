import Testing
@testable import i860Xp

/// The source exception of section 7.4.1, and the fsr bit that records it: "SE (Source
/// Exception) is set when one of the source operands of a floating-point operation is
/// invalid; it is cleared when all the input operands are valid. Invalid input operands
/// include denormals, infinities, and all NaNs (both quiet and signaling)."
///
/// FTE gates the trap alone — "the FTE bit, if clear, disables all floating-point
/// traps" — so SE is written whether or not the trap is taken.
@Suite struct SourceExceptionTests {
    static let SE: UInt32 = 1 << 8
    static let FTE: UInt32 = 1 << 5
    static let FT: UInt32 = 1 << 12

    /// Runs one `fadd.ss f2,f3,f4` with the given operands and says what happened.
    static func add(_ left: UInt32, _ right: UInt32, traps: Bool) -> (se: Bool, trapped: Bool, result: UInt32) {
        var (cpu, bus) = machine([Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.nop, Asm.nop])
        cpu[f: 2] = left
        cpu[f: 3] = right
        cpu[.fsr] = traps ? FTE : 0
        step(&cpu, &bus, 1)
        return (cpu[.fsr] & SE != 0, cpu.pc == 0xFFFF_FF00 && cpu[.psr] & FT != 0, cpu[f: 4])
    }

    @Test func ordinaryOperandsClearIt() {
        let (se, trapped, result) = Self.add(Float(1.5).bitPattern, Float(2.25).bitPattern, traps: true)
        #expect(!se && !trapped)
        #expect(result == Float(3.75).bitPattern)
    }

    /// Zero is a valid operand, which is what separates it from a denormal.
    @Test func zeroIsValid() {
        let (se, trapped, _) = Self.add(0, Float(1.0).bitPattern, traps: true)
        #expect(!se && !trapped)
    }

    @Test func aDenormalIsInvalid() {
        let (se, trapped, result) = Self.add(1, Float(1.0).bitPattern, traps: true)   // the smallest denormal
        #expect(se && trapped)
        #expect(result == 0, "the instruction does not run")
    }

    @Test func anInfinityIsInvalid() {
        let (se, trapped, _) = Self.add(Float.infinity.bitPattern, Float(1.0).bitPattern, traps: true)
        #expect(se && trapped)
    }

    @Test func aNaNIsInvalid() {
        let quiet = Float.nan.bitPattern
        let signaling = Float.signalingNaN.bitPattern
        #expect(Self.add(quiet, Float(1.0).bitPattern, traps: true).se)
        #expect(Self.add(signaling, Float(1.0).bitPattern, traps: true).se)
    }

    /// Either operand will do it.
    @Test func theSecondOperandCountsToo() {
        let (se, trapped, _) = Self.add(Float(1.0).bitPattern, Float.infinity.bitPattern, traps: true)
        #expect(se && trapped)
    }

    /// With FTE clear the bit is still written, and the instruction still runs.
    @Test func maskedTrapsStillRecordIt() {
        let (se, trapped, result) = Self.add(Float.infinity.bitPattern, Float(1.0).bitPattern, traps: false)
        #expect(se, "SE is set whether or not the trap is enabled")
        #expect(!trapped)
        #expect(result == Float.infinity.bitPattern, "and the operation is carried out")
    }

    /// "It is cleared when all the input operands are valid": a later good operation
    /// clears what an earlier bad one set.
    @Test func aGoodOperationClearsIt() {
        var (cpu, bus) = machine([
            Asm.fp(0x30, 2, 3, 4, Asm.ss),      // infinity + 1
            Asm.fp(0x30, 5, 6, 7, Asm.ss),      // 1.5 + 2.25
            Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float.infinity.bitPattern
        cpu[f: 3] = Float(1.0).bitPattern
        cpu[f: 5] = Float(1.5).bitPattern
        cpu[f: 6] = Float(2.25).bitPattern
        step(&cpu, &bus, 2)
        #expect(cpu[.fsr] & Self.SE == 0)
    }

    /// The graphics unit is not marked SE in Appendix D: fiadd takes its operands as
    /// integers, and no bit pattern is invalid.
    @Test func theGraphicsUnitHasNoSourceException() {
        var (cpu, bus) = machine([Asm.fp(0x49, 2, 3, 4, Asm.ss), Asm.nop, Asm.nop])
        cpu[f: 2] = Float.infinity.bitPattern
        cpu[f: 3] = 1
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 1)
        #expect(cpu.pc != 0xFFFF_FF00)
        #expect(cpu[f: 4] == Float.infinity.bitPattern &+ 1)
    }

    /// Nor is fmlow — section 6.3.2: it "does not cause source- or result-exception
    /// traps".
    @Test func fmlowHasNoSourceException() {
        var (cpu, bus) = machine([Asm.fp(0x21, 2, 4, 6, Asm.dd), Asm.nop, Asm.nop])
        cpu[f: 2] = 0; cpu[f: 3] = 0x7FF0_0000        // an infinity
        cpu[f: 4] = 5; cpu[f: 5] = 0
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 1)
        #expect(cpu.pc != 0xFFFF_FF00)
    }
}
