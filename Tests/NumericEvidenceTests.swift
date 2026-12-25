import Testing
@testable import i860Xp

struct NumericEvidenceTests {
    // Intel 240329-003 §6.3.2, p. 6-8: low 53 product bits and top product bit.
    // Bit-column addition is an independent oracle, not multipliedFullWidth.
    private func lowProduct(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var columns = [Int](repeating: 0, count: 107)
        for i in 0..<53 where a >> i & 1 != 0 {
            for j in 0..<53 where b >> j & 1 != 0 { columns[i + j] += 1 }
        }
        for i in 0..<106 {
            columns[i + 1] += columns[i] / 2
            columns[i] %= 2
        }
        var result = UInt64(columns[105]) << 53
        for i in 0..<53 { result |= UInt64(columns[i]) << i }
        return result
    }

    @Test func multiplyLowMatchesBitColumns() {
        let fractions: [UInt64] = [0, 1, 3, 0xFFFF_FFFF, 0x8000_0000_0000,
                                   0x8_0000_0000_0000, 0xF_FFFF_FFFF_FFFE, 0xF_FFFF_FFFF_FFFF]
        for a in fractions {
            for b in fractions {
                var cpu = i860Xp()
                cpu.setFPair(2, 0x3FF0_0000_0000_0000 | a)
                cpu.setFPair(4, 0xC010_0000_0000_0000 | b)
                cpu.c[.fsr] = Consts.fsrFTE | Consts.fsrSE
                let status = cpu.c[.fsr]
                MultiplierUnit.multiplyLow(&cpu, Asm.fp(0x21, 2, 4, 6, Asm.dd))
                #expect(cpu.fPair(6) & 0x003F_FFFF_FFFF_FFFF == lowProduct(a | 1 << 52, b | 1 << 52))
                #expect(cpu.c[.fsr] == status | Consts.fsrMRP)   // no result status; the last stage is double
                #expect(!cpu.trapQueued)
            }
        }
    }

    // §6.3.2 also permits integer operands without requiring normal FP encodings.
    @Test func multiplyLowIntegerProjection() {
        let operands: [UInt32] = [0, 1, 0x8000_0000, 0xFFFF_FFFF, 0x1234_5678]
        for a in operands {
            for b in operands {
                var cpu = i860Xp()
                cpu.setFPair(2, UInt64(a))
                cpu.setFPair(4, UInt64(b))
                cpu.c[.fsr] = Consts.fsrFTE
                MultiplierUnit.multiplyLow(&cpu, Asm.fp(0x21, 2, 4, 6, Asm.dd))
                #expect(cpu[f: 6] == a &* b)
                #expect(!cpu.trapQueued)
            }
        }
    }

    // §6.3.3, p. 6-9: absolute mantissa error < 2^-7. These finite samples
    // use a stricter residual tolerance, not an exhaustive proof or chip-table oracle.
    @Test(arguments: [false, true], [UInt32(0), 1, 2, 3])
    func reciprocalResiduals(root: Bool, mode: UInt32) {
        for exponent in [-120, -60, -1, 0, 1, 60, 120] {
            for fraction in [1.0, 1.125, 1.5, 1.875] {
                let x = Double(sign: .plus, exponent: exponent, significand: fraction)
                let q = MultiplierUnit.approximation(double: x.bitPattern, root: root, mode: mode)!
                let residual = root ? (q * q) * x - 1 : q * x - 1
                #expect(abs(residual) < 0x1p-10)
                let single = Float(x)
                let qs = Double(MultiplierUnit.approximation(single: UInt64(single.bitPattern), root: root, mode: mode)!)
                let singleResidual = root ? (qs * qs) * Double(single) - 1 : qs * Double(single) - 1
                #expect(abs(singleResidual) < 0x1p-10)
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func reciprocalInvalidSources(wide: Bool, root: Bool) {
        for value in [0.0, -0.0, -4.0] {
            if value == -4 && !root { continue }
            var cpu = i860Xp()
            cpu.c[.fsr] = Consts.fsrFTE
            if wide { cpu.setFPair(2, value.bitPattern) }
            else { cpu[f: 2] = Float(value).bitPattern }
            cpu.setFPair(6, 0x1234_5678_9ABC_DEF0)
            MultiplierUnit.reciprocal(&cpu, Asm.fp(root ? 0x23 : 0x22, 0, 2, 6, wide ? Asm.dd : Asm.ss), ofSquareRoot: root)
            #expect(cpu.trapQueued)
            #expect(cpu.c[.fsr] & Consts.fsrSE != 0)
            #expect(cpu.fPair(6) == 0x1234_5678_9ABC_DEF0)
        }
    }
}
