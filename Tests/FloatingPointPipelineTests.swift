import Testing
@testable import i860Xp

/// The two instructions whose manual text this core used to contradict: the
/// conversions, which are adder instructions and deliver 64-bit results, and fmlow,
/// whose bit 53 says whether the significands' product normalised.
@Suite struct FloatingPointPipelineTests {

    /// Section 6.4.3: "fdest ← 64-bit value with low-order 32 bits equal to integer
    /// part of fsrc1 rounded" — a 64-bit value, so the pair is written, not the low
    /// register alone.
    @Test func fixDeliversSixtyFourBits() {
        var (cpu, bus) = machine([Asm.fp(0x32, 2, 0, 4, Asm.sd), Asm.nop, Asm.nop])
        cpu[f: 2] = Float(-7.5).bitPattern
        cpu[f: 5] = 0xDEAD_BEEF                     // the high half of the pair
        step(&cpu, &bus, 1)
        #expect(cpu[f: 4] == UInt32(bitPattern: -8))   // to nearest even
        #expect(cpu[f: 5] == 0)                        // and the high half is written too
    }

    /// ftrunc is "identical to fix … except that RM is not consulted; rounding is
    /// always toward zero".
    @Test func ftruncIgnoresTheRoundingMode() {
        var (cpu, bus) = machine([Asm.fp(0x3A, 2, 0, 4, Asm.sd), Asm.nop, Asm.nop])
        cpu[f: 2] = Float(-7.5).bitPattern
        step(&cpu, &bus, 1)
        #expect(cpu[f: 4] == UInt32(bitPattern: -7))
    }

    /// "pfix.p fsrc1, fdest — fdest ← last stage adder result. Advance A pipeline one
    /// stage. A pipeline first stage ← 64-bit value with low-order 32 bits equal to
    /// integer part of fsrc1 rounded." So three pfix instructions are needed before
    /// the first conversion comes back out.
    @Test func pfixGoesThroughTheAdderPipeline() {
        // A cycle executes the whole aligned pair, so each pfix is paired with a nop
        // and one cycle is one conversion.
        let convert = Asm.fp(0x32, 2, 0, 4, Asm.sd | Asm.piped)
        var (cpu, bus) = machine([convert, Asm.nop, convert, Asm.nop,
                                  convert, Asm.nop, convert, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = Float(21.0).bitPattern
        // Three conversions fill the adder's three stages; the fourth brings the first
        // one back out.
        var seen: [UInt32] = []
        for _ in 1...4 {
            step(&cpu, &bus, 2)                     // one cycle: the pfix and its nop
            seen.append(cpu[f: 4])
        }
        #expect(seen == [0, 0, 0, 21], "what the register took on each of the four: \(seen)")
    }

    /// The same for pftrunc, and it shares the pipeline with pfadd, which is what
    /// makes it an adder instruction and not a thing of its own.
    @Test func pftruncSharesTheAdderWithPfadd() {
        var (cpu, bus) = machine([
            Asm.fp(0x3A, 2, 0, 4, Asm.sd | Asm.piped),   // pftrunc: 9 enters the adder
            Asm.fp(0x30, 6, 7, 5, Asm.sd | Asm.piped),   // pfadd: pushes it along
            Asm.fp(0x30, 6, 7, 5, Asm.sd | Asm.piped),
            Asm.fp(0x30, 6, 7, 8, Asm.sd | Asm.piped),   // and now it comes out
            Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(9.75).bitPattern
        cpu[f: 6] = Float(1.0).bitPattern
        cpu[f: 7] = Float(2.0).bitPattern
        step(&cpu, &bus, 4)
        #expect(cpu[f: 8] == 9)
    }

    /// Section 6.3.2: bit 53 is "most significant bit of (fsrc1 mantissa × fsrc2
    /// mantissa)". Two significands at the top of their range make a product above
    /// 2^105, and the bit is set.
    @Test func fmlowSaysWhetherTheProductNormalised() {
        var (cpu, bus) = machine([Asm.fp(0x21, 2, 4, 6, Asm.dd), Asm.nop, Asm.nop])
        // Stored fractions of all ones: significands just under 2^53.
        cpu[f: 2] = 0xFFFF_FFFF; cpu[f: 3] = 0x000F_FFFF
        cpu[f: 4] = 0xFFFF_FFFF; cpu[f: 5] = 0x000F_FFFF
        step(&cpu, &bus, 1)
        #expect(cpu[f: 7] & (1 << 21) != 0)         // bit 53 of the pair
    }

    /// And the use the instruction exists for: "the low-order 32 bits of the result
    /// are the same as the low-order 32 bits of an integer multiply".
    @Test func fmlowMultipliesThirtyTwoBitIntegers() {
        for (a, b) in [(UInt32(3), UInt32(5)), (0xFFFF_FFFF, 2), (123_456, 98_765)] {
            var (cpu, bus) = machine([Asm.fp(0x21, 2, 4, 6, Asm.dd), Asm.nop, Asm.nop])
            cpu[f: 2] = a; cpu[f: 3] = 0
            cpu[f: 4] = b; cpu[f: 5] = 0
            step(&cpu, &bus, 1)
            #expect(cpu[f: 6] == a &* b, "\(a) × \(b)")
        }
    }
}
