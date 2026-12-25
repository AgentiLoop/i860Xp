import Testing
@testable import i860Xp

/// Numeric consequences of Intel 240329-003, Table 6-2 (printed 6-17 / PDF 105).
/// See Documentation/Manufacturer-routing-and-ROM-evidence.md for the local scan
/// identity and cell recovery. No production selector or existing routing table
/// supplies these expectations. Inputs: src1=2, src2=3, KR=5, KI=7, T=11, M=13, A=17.
struct ManufacturerRoutingEvidenceTests {
    // Each row is (new product, new sum, new difference, next T, next KR, next KI).
    private static let outcomes: [(Double, Double, Double, Double, Double, Double)] = [
        // PFAM/PFSM, DPC 0...15.
        (15, 15, -11, 11, 5, 7),
        (15, 24,  -2, 11, 2, 7),
        (15, 19, -15, 13, 5, 7),
        (15, 28,  -6, 13, 2, 7),
        (21, 15, -11, 11, 5, 7),
        (21, 24,  -2, 11, 5, 2),
        (21, 19, -15, 13, 5, 7),
        (21, 28,  -6, 13, 5, 2),
        (85,  5,  -1, 13, 5, 7),
        ( 6, 30,   4, 11, 5, 7),
        (85,  5,  -1, 11, 5, 7),
        ( 6, 28,  -6, 13, 5, 7),
        (119, 5,  -1, 13, 5, 7),
        ( 6, 24,  -2, 11, 5, 7),
        (119, 5,  -1, 11, 5, 7),
        ( 6, 28,  -6, 11, 5, 7),
        // PFMAM/PFMSM, DPC 0...14; DPC 15 is reserved, not a hardware oracle.
        (15, 15, -11, 11, 5, 7),
        (15, 24,  -2, 11, 2, 7),
        (15, 15, -11, 13, 5, 7),
        (15, 24,  -2, 13, 2, 7),
        (21, 15, -11, 11, 5, 7),
        (21, 24,  -2, 11, 5, 2),
        (21, 15, -11, 13, 5, 7),
        (21, 24,  -2, 13, 5, 2),
        (65,  5,  -1, 13, 5, 7),
        ( 6, 26,   0, 11, 5, 7),
        (65,  5,  -1, 11, 5, 7),
        ( 6, 24,  -2, 13, 5, 7),
        (91,  5,  -1, 13, 5, 7),
        ( 6, 24,  -2, 11, 5, 7),
        (91,  5,  -1, 11, 5, 7)
    ]

    @Test(arguments: 0..<31, [false, true])
    func manufacturerNumericRows(row: Int, wide: Bool) {
        let (product, sum, difference, transfer, real, imaginary) = Self.outcomes[row]
        func bits(_ value: Double) -> UInt64 {
            wide ? value.bitPattern : UInt64(Float(value).bitPattern)
        }
        func holding(_ value: Double) -> UInt64 {
            if wide { return value.bitPattern }
            let raw = UInt64(Float(value).bitPattern)
            return (raw >> 31) << 63 | ((raw >> 23) & 255) << 52 | (raw & 0x7FFFFF) << 29
        }
        for subtract in [false, true] {
            var cpu = i860Xp()
            cpu.reset(interruptPin: false)
            cpu.setFPair(2, bits(2))
            cpu.setFPair(4, bits(3))
            cpu.kr = holding(5)
            cpu.ki = holding(7)
            cpu.t = holding(11)
            cpu.adder.exit = i860Xp.makeLatch(wide, 17, 17)
            cpu.multiplier.middle = i860Xp.makeLatch(wide, 13, 13)
            cpu.multiplier.exit = i860Xp.makeLatch(wide, 13, 13)
            let fromAdder = row < 16
            let dpc = fromAdder ? row : row - 16
            let flags = (wide ? Asm.dd : Asm.ss) | (fromAdder ? Asm.piped : 0)
            cpu.dualOperation(Asm.fp(UInt32(dpc) | (subtract ? 0x10 : 0), 2, 4, 6, flags))
            #expect(cpu.multiplier.entry.value == bits(product))
            #expect(cpu.adder.entry.value == bits(subtract ? difference : sum))
            #expect(cpu.fPair(6) == bits(fromAdder ? 17 : 13))
            #expect(cpu.t == holding(transfer))
            #expect(cpu.kr == holding(real))
            #expect(cpu.ki == holding(imaginary))
            #expect(!cpu.trapQueued)
        }
    }
}
