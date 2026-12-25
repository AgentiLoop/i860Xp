import Testing
@testable import i860Xp

/// The graphics unit of section 6.6.
@Suite struct GraphicsUnitTests {
    static func pair(_ cpu: inout i860Xp, _ register: Int, _ value: UInt64) {
        cpu[f: register] = UInt32(truncatingIfNeeded: value)
        cpu[f: register + 1] = UInt32(truncatingIfNeeded: value >> 32)
    }
    static func pair(_ cpu: i860Xp, _ register: Int) -> UInt64 {
        let copy = cpu
        return UInt64(copy[f: register]) | UInt64(copy[f: register + 1]) << 32
    }

    /// Runs one graphics instruction with the given operands and pixel size.
    static func run(_ operation: UInt32, _ left: UInt64, _ right: UInt64,
                    pixelSize: UInt32 = 0, indexMask: UInt32 = 0,
                    merge: UInt64 = 0) -> (result: UInt64, merge: UInt64, psr: UInt32) {
        var (cpu, bus) = machine([Asm.fp(operation, 2, 4, 6, Asm.dd), Asm.nop, Asm.nop])
        pair(&cpu, 2, left)
        pair(&cpu, 4, right)
        cpu[.psr] = pixelSize << 22 | indexMask << 24
        cpu.merge = merge
        step(&cpu, &bus, 1)
        return (pair(cpu, 6), cpu.merge, cpu[.psr])
    }

    /// 240875-001 pages 8-32 and 8-34: faddp and faddz do "not treat pixels individually", but add
    /// "exactly as fiadd.dd does - in one 64-bit operation"; one field's carry enters the next.
    @Test(arguments: [(UInt32(0x50), UInt32(0)), (0x50, 1), (0x50, 2), (0x51, 0)])
    func theMergingAddsCarryAcrossFields(operation: UInt32, pixelSize: UInt32) {
        let left = UInt64(0xFFFF_0001_FFFF_0001), right = UInt64(0x0001_FFFF_0001_FFFF)
        let (result, _, _) = Self.run(operation, left, right, pixelSize: pixelSize)
        #expect(result == left &+ right && result == 0x0001_0001_0001_0000)
        #expect(result == Self.run(0x49, left, right).result)
        #expect(Self.run(0x51, 0xFFFF_FFFF, 1).result == 0x1_0000_0000)
    }

    /// Table 6-3: at eight-bit pixels MERGE takes fields 63…56, 47…40, 31…24 and 15…8
    /// of the sum, and is shifted right by eight first.
    @Test func faddpLoadsMergeAsTableSixThreeSays() {
        let sum = UInt64(0xAABB_CCDD_EEFF_1122)
        let (_, merge, _) = Self.run(0x50, sum, 0, pixelSize: 0, merge: 0xFF00_FF00_FF00_FF00)
        let expected = (UInt64(0xFF00_FF00_FF00_FF00) >> 8) & ~0xFF00_FF00_FF00_FF00
            | sum & 0xFF00_FF00_FF00_FF00
        #expect(merge == expected)
    }

    /// At sixteen-bit pixels the fields are six bits wide and the shift is six.
    @Test func faddpShiftsMergeBySixForSixteenBitPixels() {
        let sum = UInt64(0xAABB_CCDD_EEFF_1122)
        let (_, merge, _) = Self.run(0x50, sum, 0, pixelSize: 1, merge: 0xFFFF_FFFF_FFFF_FFFF)
        let expected = (UInt64(0xFFFF_FFFF_FFFF_FFFF) >> 6) & ~0xFC00_FC00_FC00_FC00
            | sum & 0xFC00_FC00_FC00_FC00
        #expect(merge == expected)
    }

    /// Appendix A: faddz shifts MERGE right 16 and loads fields 31…16 and 63…48.
    @Test func faddzShiftsMergeBySixteen() {
        let sum = UInt64(0xAABB_CCDD_EEFF_1122)
        let (_, merge, _) = Self.run(0x51, sum, 0, merge: .max)
        #expect(merge == 0xAABB_FFFF_EEFF_FFFF)
    }

    /// fzchks, from Appendix A: "PM ← PM shifted right by 4 bits. FOR i = 0 to 3 DO
    /// PM[i + 4] ← fsrc2(i) ≤ fsrc1(i) (unsigned); fdest(i) ← smaller of fsrc2(i) and
    /// fsrc1(i) OD. MERGE ← 0."
    @Test func fzchksComparesFourFieldsAndFillsTheTopOfTheMask() {
        //            field 3  2    1    0
        let left  = UInt64(0x0005_0005_0005_0005)
        let right = UInt64(0x0009_0001_0009_0001)   // smaller in fields 0 and 2
        let (result, merge, psr) = Self.run(0x5F, left, right, indexMask: 0xFF, merge: 0xDEAD)
        #expect(result == 0x0005_0001_0005_0001, "the smaller of each pair")
        #expect((psr >> 24) & 0xFF == 0x0F | 0x50, "PM >> 4, then bits 4…7 from the comparisons")
        #expect(merge == 0, "MERGE ← 0")
    }

    /// fzchkl is the same with two 32-bit fields, a shift of two, and PM[i + 6].
    @Test func fzchklComparesTwoFields() {
        let left  = UInt64(0x0000_0005_0000_0005)
        let right = UInt64(0x0000_0009_0000_0001)   // smaller in field 0 only
        let (result, _, psr) = Self.run(0x57, left, right, indexMask: 0xFF)
        #expect(result == 0x0000_0005_0000_0001)
        #expect((psr >> 24) & 0xFF == 0x3F | 0x40, "PM >> 2, then bits 6 and 7")
    }

    /// form, from Appendix A: "fdest ← fsrc1 OR MERGE. MERGE ← 0."
    @Test func formOrsTheMergeRegisterAndEmptiesIt() {
        var (cpu, bus) = machine([Asm.fp(0x5A, 2, 0, 6, Asm.dd), Asm.nop, Asm.nop])
        Self.pair(&cpu, 2, 0x0F0F_0F0F_0F0F_0F0F)
        cpu.merge = 0xF0F0_F0F0_F0F0_F0F0
        step(&cpu, &bus, 1)
        #expect(Self.pair(cpu, 6) == 0xFFFF_FFFF_FFFF_FFFF)
        #expect(cpu.merge == 0)
    }
}
