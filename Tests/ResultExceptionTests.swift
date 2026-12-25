import Testing
@testable import i860Xp

/// The result exceptions of section 7.4.2 — overflow, underflow and inexact — and the
/// thing that makes them awkward: they are not reported where they happen. "Result
/// exceptions are reported on the next floating-point, fst.x, or pst.x (and sometimes
/// fld, pfld, ixfr) instruction after the scalar operation."
@Suite struct ResultExceptionTests {
    static let FZ: UInt32 = 1 << 0, TI: UInt32 = 1 << 1, FTE: UInt32 = 1 << 5
    static let MO: UInt32 = 1 << 10
    static let AO: UInt32 = 1 << 14
    static let FT: UInt32 = 1 << 12

    /// Two multiplies: the first overflows, the second is where it is reported.
    @Test func overflowIsReportedByTheNextInstruction() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,   // fmul.ss: overflows
            Asm.fp(0x20, 5, 5, 6, Asm.ss), Asm.nop,   // the next one reports it
            Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[f: 5] = Float(1.0).bitPattern
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)      // one cycle: the fmul and its nop
        #expect(cpu.pc != 0xFFFF_FF00, "the instruction that overflows does not trap")
        #expect(cpu[f: 4] == Float.infinity.bitPattern)
        step(&cpu, &bus, 1)      // the reporting instruction, which traps
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.FT != 0, "the next one does")
        #expect(cpu[.fsr] & Self.MO != 0, "and says which unit it was")
        #expect(cpu[f: 6] == 0, "the reporting instruction does not run")
    }

    /// The register the result went to is in RR, bits 21…17 of the fsr.
    @Test func theResultRegisterIsRecorded() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 9, Asm.ss), Asm.nop,
            Asm.fp(0x20, 5, 5, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect((cpu[.fsr] >> 17) & 31 == 9)
    }

    /// With FTE clear nothing is reported, and the operation stands.
    @Test func maskedTrapsReportNothing() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fp(0x20, 5, 5, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[f: 5] = Float(2.0).bitPattern
        cpu[.fsr] = 0
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc != 0xFFFF_FF00)
        #expect(cpu[f: 6] == Float(4.0).bitPattern)
    }

    /// "Inexact result (when TI is set)" — and it "occurs frequently", so without TI
    /// an inexact result must pass in silence.
    @Test func inexactNeedsTI() {
        func run(ti: Bool) -> Bool {
            var (cpu, bus) = machine([
                Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.nop,   // 1 + 2^-30: inexact in single
                Asm.fp(0x30, 2, 2, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
            ])
            cpu[f: 2] = Float(1.0).bitPattern
            cpu[f: 3] = Float(0x1p-30).bitPattern
            cpu[.fsr] = Self.FTE | (ti ? Self.TI : 0)
            step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
            return cpu.pc == 0xFFFF_FF00
        }
        #expect(!run(ti: false), "without TI an inexact result is nobody's business")
        #expect(run(ti: true), "with TI it is reported")
    }

    /// "Underflow (when FZ is clear)": setting FZ takes it out of the class.
    @Test func underflowIsSilencedByFZ() {
        func run(fz: Bool) -> Bool {
            var (cpu, bus) = machine([
                Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,   // a product too small to be normal
                Asm.fp(0x20, 5, 5, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
            ])
            cpu[f: 2] = Float(1e-30).bitPattern
            cpu[f: 3] = Float(1e-20).bitPattern
            cpu[.fsr] = Self.FTE | (fz ? Self.FZ : 0)
            step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
            return cpu.pc == 0xFFFF_FF00
        }
        #expect(run(fz: false), "with FZ clear an underflow is reported")
        #expect(!run(fz: true), "with FZ set it is not")
    }

    /// A floating-point store reports one too, and does not store when it does.
    @Test func aStoreReportsAndDoesNotStore() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fst(8, 0x40, 7, size: 4), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[f: 8] = 0xDEAD_BEEF
        cpu[r: 7] = 0
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.FT != 0)
        #expect(bus.longRead(at: 0x40) == 0, "nothing was stored")
    }

    /// An ordinary pair of operations reports nothing at all.
    @Test func cleanArithmeticIsSilent() {
        var (cpu, bus) = machine([
            Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fp(0x20, 2, 3, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(1.5).bitPattern
        cpu[f: 3] = Float(2.25).bitPattern
        cpu[.fsr] = Self.FTE | Self.TI
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc != 0xFFFF_FF00)
        #expect(cpu[f: 4] == Float(3.75).bitPattern && cpu[f: 6] == Float(3.375).bitPattern)
    }

    /// The conversions signal overflow and nothing else (section 6.4.3).
    @Test func theConversionsSignalOverflowOnly() {
        var (cpu, bus) = machine([
            Asm.fp(0x32, 2, 0, 4, Asm.sd), Asm.nop,   // fix of something far too large
            Asm.fp(0x30, 5, 5, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(1e30).bitPattern
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[.fsr] & Self.AO != 0)
    }
}


/// The "sometimes" of section 7.4.2: "the instructions fld, pfld and ixfr report
/// result exceptions when the fdest of these instructions overlap the fdest of the
/// instruction that caused the exception" — and when they do not overlap, they say
/// nothing and the exception waits for an instruction that does report it.
@Suite struct OverlappingReportTests {
    static let FTE: UInt32 = 1 << 5
    static let FT: UInt32 = 1 << 12

    /// A single-precision overflow into f4, then a load of f4: the load reports it.
    @Test func aLoadOverTheResultReportsIt() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fld(0x40, 7, 4, size: 4), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.FT != 0)
        #expect(cpu[f: 4] == Float.infinity.bitPattern, "and the load did not happen")
    }

    /// The same overflow with the load going somewhere else: no report, and the load
    /// happens. The exception is still owed, and the floating-point instruction after
    /// it is where it comes out.
    @Test func aLoadElsewhereSaysNothingAndTheResultStillWaits() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fld(0x40, 7, 10, size: 4), Asm.nop,
            Asm.fp(0x30, 5, 5, 6, Asm.ss), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[.fsr] = Self.FTE
        bus.writeLong(0x1234_5678, at: 0x40 ^ 4)       // the bus's own lanes
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 2)
        #expect(cpu.pc != 0xFFFF_FF00, "a load that does not overlap reports nothing")
        #expect(cpu[f: 10] == 0x1234_5678, "and it loads")
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00, "the next floating-point instruction reports it")
    }

    /// A double result occupies a pair, so a load of either register overlaps it.
    @Test func eitherHalfOfAPairOverlaps() {
        for destination in [4, 5] {
            var (cpu, bus) = machine([
                Asm.fp(0x20, 2, 4, 4, Asm.dd), Asm.nop,
                Asm.fld(0x40, 7, destination, size: 4), Asm.nop, Asm.nop, Asm.nop
            ])
            // 1e300 in both operands, so the product overflows a double.
            let huge = Double(1e300).bitPattern
            cpu[f: 2] = UInt32(truncatingIfNeeded: huge); cpu[f: 3] = UInt32(truncatingIfNeeded: huge >> 32)
            cpu[f: 4] = UInt32(truncatingIfNeeded: huge); cpu[f: 5] = UInt32(truncatingIfNeeded: huge >> 32)
            cpu[.fsr] = Self.FTE
            step(&cpu, &bus, 2)
            step(&cpu, &bus, 1)
            #expect(cpu.pc == 0xFFFF_FF00, "f\(destination) overlaps the pair f4:f5")
        }
    }

    /// ixfr is in the same sentence of the manual, and behaves the same way.
    @Test func ixfrReportsWhenItOverlaps() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.ixfr(9, 4), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[r: 9] = 0xABCD
        cpu[.fsr] = Self.FTE
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[f: 4] == Float.infinity.bitPattern, "the transfer did not happen")
    }

    /// With traps masked none of this applies: a load over the result just loads.
    @Test func maskedTrapsLeaveLoadsAlone() {
        var (cpu, bus) = machine([
            Asm.fp(0x20, 2, 3, 4, Asm.ss), Asm.nop,
            Asm.fld(0x40, 7, 4, size: 4), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(3e38).bitPattern
        cpu[f: 3] = Float(3e38).bitPattern
        cpu[.fsr] = 0
        bus.writeLong(0x0F0F_0F0F, at: 0x40 ^ 4)
        step(&cpu, &bus, 4)
        #expect(cpu.pc != 0xFFFF_FF00)
        #expect(cpu[f: 4] == 0x0F0F_0F0F)
    }
}
