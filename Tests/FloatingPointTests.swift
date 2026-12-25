import Testing
@testable import i860Xp

private func single(_ value: Float) -> UInt32 { value.bitPattern }
private func setDouble(_ cpu: inout i860Xp, _ register: Int, _ value: Double) {
    cpu[f: register] = UInt32(truncatingIfNeeded: value.bitPattern)
    cpu[f: register + 1] = UInt32(truncatingIfNeeded: value.bitPattern >> 32)
}
private func double(_ cpu: i860Xp, _ register: Int) -> Double {
    Double(bitPattern: UInt64(cpu[f: register]) | UInt64(cpu[f: register + 1]) << 32)
}

@Test func scalarArithmetic() {
    let program: [UInt32] = [
        Asm.fp(0x30, 2, 3, 4, Asm.ss),     // fadd.ss f2,f3,f4
        Asm.fp(0x31, 2, 3, 5, Asm.ss),     // fsub.ss
        Asm.fp(0x20, 2, 3, 6, Asm.ss),     // fmul.ss
        Asm.fp(0x30, 2, 3, 8, Asm.sd),     // fadd.sd → f9:f8
        Asm.fp(0x20, 10, 12, 14, Asm.dd),  // fmul.dd
        Asm.fp(0x31, 10, 12, 16, Asm.dd),  // fsub.dd
        Asm.fp(0x30, 10, 12, 18, 0x100),   // fadd.ds is not valid but narrows here
        Asm.fp(0x33, 2, 0, 20, Asm.sd),    // famov.sd
        Asm.fp(0x33, 10, 0, 22, 0x100),    // famov.ds
        Asm.fp(0x30, 2, 3, 0, Asm.ss),     // into f0: discarded
        Asm.fp(0x21, 24, 26, 28, Asm.dd),  // fmlow.dd
        Asm.nop,
    ]
    var (cpu, bus) = machine(program)
    cpu[f: 2] = single(1.5)
    cpu[f: 3] = single(2.25)
    setDouble(&cpu, 10, 3.0)
    setDouble(&cpu, 12, 0.125)
    cpu[f: 24] = 0x0001_0003; cpu[f: 25] = 0x8000_0000
    cpu[f: 26] = 0x0000_0005; cpu[f: 27] = 0
    step(&cpu, &bus, program.count)
    #expect(cpu[f: 4] == single(3.75) && cpu[f: 5] == single(-0.75) && cpu[f: 6] == single(3.375))
    #expect(double(cpu, 8) == 3.75)
    #expect(double(cpu, 14) == 0.375 && double(cpu, 16) == 2.875)
    #expect(cpu[f: 18] == single(3.125))
    #expect(double(cpu, 20) == 1.5 && cpu[f: 22] == single(3.0))
    #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0)
    // Section 6.3.2: the low 53 bits of the significands' product, and bit 53 is that
    // product's most significant bit — here clear, since the product is below 2^105.
    #expect(cpu[f: 28] == 0x0005_000F && cpu[f: 29] == 0)
}

@Test func conversionsAndTransfers() {
    let program: [UInt32] = [
        Asm.fp(0x32, 2, 0, 4, Asm.sd),     // fix.sd: fsr rounding
        Asm.fp(0x3A, 3, 0, 5, Asm.sd),     // ftrunc.sd
        Asm.fp(0x32, 10, 0, 6, Asm.dd),    // fix.dd
        Asm.fp(0x3A, 12, 0, 7, Asm.dd),    // ftrunc.dd: too large
        Asm.fxfr(4, 20), Asm.ixfr(20, 8),
        Asm.addui(0x0008, 0, 21), Asm.stc(21, .fsr), // round up
        Asm.fp(0x32, 2, 0, 9, Asm.sd),
        Asm.fp(0x3A, 2, 0, 14, Asm.sd),
    ]
    var (cpu, bus) = machine(program)
    cpu[.fsr] = 0
    cpu[f: 2] = single(2.5)
    cpu[f: 3] = single(-2.75)
    setDouble(&cpu, 10, -3.5)
    setDouble(&cpu, 12, 1e12)
    step(&cpu, &bus, program.count)
    #expect(cpu[f: 4] == 2 && cpu[f: 5] == 0xFFFF_FFFE) // nearest even; toward zero
    #expect(cpu[f: 6] == 0xFFFF_FFFC && cpu[f: 7] == 0x7FFF_FFFF)
    #expect(cpu[r: 20] == 2 && cpu[f: 8] == 2)
    #expect(cpu[f: 9] == 3 && cpu[f: 14] == 2)
}

@Test func roundingModes() {
    // 1 + 2⁻³⁰ and −1 − 2⁻³⁰ are not single-precision numbers.
    for (mode, positive, negative): (UInt32, Float, Float) in [
        (0, 1, -1), (1, 1, (-1 as Float).nextDown), (2, (1 as Float).nextUp, -1), (3, 1, -1),
    ] {
        var (cpu, bus) = machine([Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.fp(0x31, 5, 3, 6, Asm.ss),
                                  Asm.fp(0x30, 10, 12, 14, 0x100), Asm.fp(0x20, 7, 7, 8, Asm.ss)])
        cpu[.fsr] = mode << 2
        cpu[f: 2] = single(1); cpu[f: 3] = single(0x1p-30); cpu[f: 5] = single(-1)
        setDouble(&cpu, 10, 1); setDouble(&cpu, 12, 0x1p-30)
        cpu[f: 7] = single((1 as Float).nextUp) // (1 + ulp)², just above 1 + 2 ulp
        step(&cpu, &bus, 4)
        #expect(cpu[f: 4] == single(positive), "mode \(mode)")
        #expect(cpu[f: 6] == single(negative), "mode \(mode)")
        #expect(cpu[f: 14] == single(positive), "narrowing, mode \(mode)")
        // The product is 1 + 2 ulp + ulp²: only rounding up leaves 1 + 2 ulp.
        let twoUlps = (1 as Float).nextUp.nextUp
        #expect(cpu[f: 8] == single(mode == 2 ? twoUlps.nextUp : twoUlps), "product, mode \(mode)")
    }
}

@Test func reciprocalAndSourceException() {
    var (cpu, bus) = machine([Asm.fp(0x22, 0, 2, 4, Asm.ss), Asm.fp(0x23, 0, 3, 5, Asm.sd),
                              Asm.fp(0x22, 0, 10, 12, Asm.dd), Asm.fp(0x22, 0, 0, 20, Asm.ss)])
    cpu[.fsr] = 0
    cpu[f: 2] = single(4); cpu[f: 3] = single(16)
    setDouble(&cpu, 10, -8)
    step(&cpu, &bus, 4)
    #expect(cpu[f: 4] == single(0.25) && double(cpu, 5) == 0.25)
    #expect(double(cpu, 12) == -0.125)
    #expect(cpu[.psr] & 0x1000 == 0 && cpu[f: 20] == 0) // zero without FTE: nothing happens
    // With traps enabled a zero source is a floating-point trap with the SE bit.
    (cpu, bus) = machine([Asm.fp(0x22, 0, 0, 6, Asm.ss), Asm.nop])
    cpu[.fsr] = 0x20
    step(&cpu, &bus, 1)
    #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & 0x1000 != 0 && cpu[.fsr] & 0x100 != 0 && cpu[.fir] == 0x1000)
    // frsqr of a negative number as well.
    (cpu, bus) = machine([Asm.fp(0x23, 0, 2, 6, Asm.ss), Asm.nop])
    cpu[.fsr] = 0x20
    cpu[f: 2] = single(-4)
    step(&cpu, &bus, 1)
    #expect(cpu[.psr] & 0x1000 != 0)
}

@Test func reciprocalSquareRoot() {
    var (cpu, bus) = machine([Asm.fp(0x23, 0, 2, 4, Asm.ss), Asm.fp(0x23, 0, 2, 6, Asm.sd)])
    cpu[.fsr] = 0
    cpu[f: 2] = single(16)
    step(&cpu, &bus, 2)
    #expect(cpu[f: 4] == single(0.25) && double(cpu, 6) == 0.25)
}

@Test(arguments: [false, true]) func floatLoadsAndStores(bigEndian: Bool) {
    let program = Asm.li(0x2000, 2) + [
        Asm.fst(4, 0, 2, size: 8),                  // fst.d f4
        Asm.fst(4, 8, 2, size: 4),                  // fst.l f4
        Asm.fst(8, 16, 2, size: 16),                // fst.q f8
        Asm.fld(0, 2, 12, size: 8),                 // fld.d
        Asm.fld(8, 2, 14, size: 4),                 // fld.l
        Asm.fld(16, 2, 16, size: 16, increment: true), // fld.q with auto-increment
        Asm.ldl(-16, 2, 5), Asm.ldl(-12, 2, 6),     // the double as two longs
        Asm.fld(0, 2, 0, size: 8),                  // into f0: stays zero
        Asm.nop,
    ]
    var (cpu, bus) = machine(program, bigEndian: bigEndian)
    cpu[f: 4] = 0x89AB_CDEF; cpu[f: 5] = 0x0123_4567
    for index in 0..<4 { cpu[f: 8 + index] = 0x1111_1111 * UInt32(index + 1) }
    step(&cpu, &bus, program.count)
    // A 64-bit operand lies most significant byte first on the bus in both byte orders.
    #expect(bus.longRead(at: 0x2000) == 0x0123_4567 && bus.longRead(at: 0x2004) == 0x89AB_CDEF)
    #expect(bus.longRead(at: bigEndian ? 0x2008 : 0x200C) == 0x89AB_CDEF)
    #expect(bus.longRead(at: 0x2010) == 0x2222_2222 && bus.longRead(at: 0x2014) == 0x1111_1111)
    #expect(bus.longRead(at: 0x2018) == 0x4444_4444 && bus.longRead(at: 0x201C) == 0x3333_3333)
    #expect(cpu[f: 12] == 0x89AB_CDEF && cpu[f: 13] == 0x0123_4567 && cpu[f: 14] == 0x89AB_CDEF)
    #expect((0..<4).allSatisfy { cpu[f: 16 + $0] == 0x1111_1111 * UInt32($0 + 1) })
    #expect(cpu[r: 2] == 0x2010)
    // Big-endian the upper long is at the lower address, little-endian the lower one.
    #expect(cpu[r: 5] == (bigEndian ? 0x0123_4567 : 0x89AB_CDEF))
    #expect(cpu[r: 6] == (bigEndian ? 0x89AB_CDEF : 0x0123_4567))
    #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0)
}

@Test func adderPipeline() {
    // The result of a pfadd reaches a register three pipelined adds later.
    let add = { (dest: Int) in Asm.fp(0x30, 2, 3, dest, Asm.ss | Asm.piped) }
    var (cpu, bus) = machine([add(4), add(5), add(6), add(7), Asm.fp(0x30, 10, 12, 8, Asm.dd | Asm.piped),
                              add(9), add(14), add(16), Asm.nop, Asm.nop])
    cpu[.fsr] = 0
    cpu[f: 2] = single(1.5); cpu[f: 3] = single(2.25)
    for register in 4...9 { cpu[f: register] = 0xDEAD_BEEF }
    setDouble(&cpu, 10, 1); setDouble(&cpu, 12, 2)
    step(&cpu, &bus, 4)
    #expect(cpu[f: 4] == 0 && cpu[f: 5] == 0 && cpu[f: 6] == 0 && cpu[f: 7] == single(3.75))
    step(&cpu, &bus, 4)
    #expect(cpu[f: 8] == single(3.75) && cpu[f: 9] == single(3.75) && cpu[f: 14] == single(3.75))
    #expect(double(cpu, 16) == 3) // the double comes out with its own precision
    #expect(cpu[.fsr] & 0x2000_0000 == 0)
}

@Test func multiplierPipeline() {
    let multiply = { (dest: Int, flags: UInt32) in Asm.fp(0x20, 2, 3, dest, flags | Asm.piped) }
    var (cpu, bus) = machine([multiply(4, Asm.ss), multiply(5, Asm.ss), multiply(6, Asm.ss), multiply(7, Asm.ss), Asm.nop, Asm.nop])
    cpu[.fsr] = 0
    cpu[f: 2] = single(3); cpu[f: 3] = single(0.5)
    step(&cpu, &bus, 4)
    #expect(cpu[f: 6] == 0 && cpu[f: 7] == single(1.5)) // three stages for singles
    // Doubles pass through two stages.
    (cpu, bus) = machine([Asm.fp(0x20, 10, 12, 14, Asm.dd | Asm.piped), Asm.fp(0x20, 10, 12, 16, Asm.dd | Asm.piped),
                          Asm.fp(0x20, 10, 12, 18, Asm.dd | Asm.piped), Asm.nop])
    cpu[.fsr] = 0
    setDouble(&cpu, 10, 3); setDouble(&cpu, 12, 4)
    step(&cpu, &bus, 3)
    #expect(double(cpu, 16) == 0 && double(cpu, 18) == 12)
}

@Test func loadPipeline() {
    let program = Asm.li(0x2000, 2) + [
        Asm.fld(0, 2, 4, size: 4, piped: true), Asm.fld(4, 2, 5, size: 4, piped: true),
        Asm.fld(8, 2, 6, size: 8, piped: true), Asm.fld(0, 2, 7, size: 4, piped: true),
        Asm.fld(0, 2, 8, size: 4, piped: true), Asm.fld(0, 2, 10, size: 4, piped: true),
    ]
    var (cpu, bus) = machine(program, bigEndian: true)
    bus.writeLong(0x1111_1111, at: 0x2000)
    bus.writeLong(0x2222_2222, at: 0x2004)
    bus.writeLong(0x3333_3333, at: 0x2008)
    bus.writeLong(0x4444_4444, at: 0x200C)
    step(&cpu, &bus, program.count)
    #expect(cpu[f: 4] == 0 && cpu[f: 5] == 0 && cpu[f: 6] == 0)
    #expect(cpu[f: 7] == 0x1111_1111 && cpu[f: 8] == 0x2222_2222)
    #expect(cpu[f: 10] == 0x4444_4444 && cpu[f: 11] == 0x3333_3333)
}

@Test func comparesSetTheConditionCode() {
    let cases: [(UInt32, Float, Float, Bool)] = [
        (Asm.fp(0x34, 2, 3, 0, Asm.piped), 2, 1, true),          // pfgt
        (Asm.fp(0x34, 2, 3, 0, Asm.piped), 1, 1, false),
        (Asm.fp(0x34, 2, 3, 0, Asm.piped | 0x80), 1, 1, false),  // pfle clears CC when src1 <= src2
        (Asm.fp(0x34, 2, 3, 0, Asm.piped | 0x80), 2, 1, true),
        (Asm.fp(0x35, 2, 3, 0, Asm.piped), 1, 1, true),          // pfeq
        (Asm.fp(0x35, 2, 3, 0, Asm.piped), 1, .nan, false),
    ]
    for (instruction, first, second, expected) in cases {
        var (cpu, bus) = machine([instruction, Asm.nop])
        cpu[f: 2] = single(first); cpu[f: 3] = single(second)
        step(&cpu, &bus, 1)
        #expect((cpu[.psr] & 4 != 0) == expected)
    }
}

@Test func integerAddsInFloatRegisters() {
    var (cpu, bus) = machine([Asm.fp(0x49, 2, 3, 4, Asm.ss), Asm.fp(0x4D, 2, 3, 5, Asm.ss),
                              Asm.fp(0x49, 10, 12, 14, Asm.dd), Asm.fp(0x4D, 10, 12, 16, Asm.dd)])
    cpu[f: 2] = 0xFFFF_FFFF; cpu[f: 3] = 2
    cpu[f: 10] = 0xFFFF_FFFF; cpu[f: 11] = 1; cpu[f: 12] = 1; cpu[f: 13] = 0
    step(&cpu, &bus, 4)
    #expect(cpu[f: 4] == 1 && cpu[f: 5] == 0xFFFF_FFFD)
    #expect(cpu[f: 14] == 0 && cpu[f: 15] == 2 && cpu[f: 16] == 0xFFFF_FFFE && cpu[f: 17] == 1)
}

@Test func skippedUnderKNF() {
    // KNF skips the next floating-point instruction once and clears itself.
    var (cpu, bus) = machine([Asm.orh(0, 0, 2), Asm.ori(0x8000, 0, 2), Asm.stc(2, .psr), Asm.addui(1, 0, 3),
                              Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.fp(0x30, 2, 3, 5, Asm.ss)])
    cpu[.fsr] = 0
    step(&cpu, &bus, 3)
    cpu[f: 2] = single(1); cpu[f: 3] = single(2)
    cpu[f: 4] = 7; cpu[f: 5] = 7
    step(&cpu, &bus, 3)
    #expect(cpu[r: 3] == 1) // core instructions still run
    #expect(cpu[f: 4] == 7 && cpu[f: 5] == single(3))
    #expect(cpu[.psr] & 0x8000 == 0)
}

@Test func dualOperation() {
    // DPC 1 loads KR from src1. DPC 0 then multiplies KR by src2 and adds src1 to the
    // multiplier's last stage; the sum comes out of the adder three operations later.
    let pfam = { (dpc: UInt32, src1: Int, src2: Int, dest: Int) in Asm.fp(dpc, src1, src2, dest, Asm.ss | Asm.piped) }
    let program = [pfam(1, 2, 3, 4)] + (0..<7).map { pfam(0, 5, 6, 8 + $0) }
    var (cpu, bus) = machine(program)
    cpu[.fsr] = 0
    cpu[f: 2] = single(2); cpu[f: 3] = single(9); cpu[f: 5] = single(1); cpu[f: 6] = single(3)
    step(&cpu, &bus, 7)
    #expect(cpu[f: 13] == single(1)) // 1 + an empty multiplier stage
    step(&cpu, &bus, 1)
    #expect(cpu[f: 14] == single(7)) // 1 + 2 × 3
    // pfmam delivers the multiplier's last stage instead.
    (cpu, bus) = machine([Asm.fp(1, 2, 3, 4, Asm.ss)] + (0..<4).map { Asm.fp(0, 5, 6, 8 + $0, Asm.ss) })
    cpu[.fsr] = 0
    cpu[f: 2] = single(2); cpu[f: 3] = single(9); cpu[f: 5] = single(1); cpu[f: 6] = single(3)
    step(&cpu, &bus, 5)
    #expect(cpu[f: 10] == 0 && cpu[f: 11] == single(6))
}

@Test func graphicsUnit() {
    // faddp with 16-bit pixels keeps the top six bits of each sum in MERGE; form ORs
    // MERGE into its operand and clears it.
    var (cpu, bus) = machine([Asm.orh(0x0040, 0, 2), Asm.stc(2, .psr),   // PS = 1
                              Asm.fp(0x50, 4, 6, 8, Asm.dd), Asm.fp(0x5A, 10, 0, 12, Asm.dd),
                              Asm.fp(0x5A, 10, 0, 14, Asm.dd), Asm.fp(0x51, 4, 6, 16, Asm.dd),
                              Asm.fp(0x5A, 10, 0, 18, Asm.dd), Asm.nop])
    cpu[f: 4] = 0x1234_F800; cpu[f: 5] = 0x0000_8400
    cpu[f: 6] = 0x1111_0100; cpu[f: 7] = 0x0000_0400
    cpu[f: 10] = 0x0000_0001; cpu[f: 11] = 0
    step(&cpu, &bus, 8)
    #expect(cpu[f: 8] == 0x2345_F900 && cpu[f: 9] == 0x0000_8800)
    #expect(cpu[f: 12] == 0x2000_F801 && cpu[f: 13] == 0x0000_8800)
    #expect(cpu[f: 14] == 1 && cpu[f: 15] == 0) // MERGE was cleared
    #expect(cpu[f: 18] == 0x2345_0001 && cpu[f: 19] == 0) // faddz keeps the upper 16 of each 32
}

@Test func zBufferCheckAndPixelStore() {
    // fzchks keeps the smaller of each pair of 16-bit values and records which were
    // not larger in PM bits 7–4; pst.d then stores the pixels PM bits 3–0 select.
    let program = Asm.li(0x2000, 2) + [
        Asm.orh(0x0040, 0, 3), Asm.stc(3, .psr),          // 16-bit pixels, PM clear
        Asm.fp(0x5F, 4, 6, 8, Asm.dd),                    // fzchks f4,f6,f8
        Asm.ldc(.psr, 20),
        Asm.fp(0x5F, 4, 6, 8, Asm.dd),                    // again: the first result moves to bits 3–0
        Asm.pstd(10, 0, 2), Asm.ldc(.psr, 21),
        Asm.pstd(10, 8, 2), Asm.ldc(.psr, 22),
        Asm.nop,
    ]
    var (cpu, bus) = machine(program, bigEndian: true)
    cpu[f: 4] = 0x0002_0001; cpu[f: 5] = 0x0004_0003
    cpu[f: 6] = 0x0002_0000; cpu[f: 7] = 0x0001_0005
    cpu[f: 10] = 0x3333_4444; cpu[f: 11] = 0x1111_2222
    step(&cpu, &bus, program.count)
    #expect(cpu[f: 8] == 0x0002_0000 && cpu[f: 9] == 0x0001_0003)
    #expect(cpu[r: 20] >> 24 == 0xB0) // pixels 3, 1 and 0 passed
    #expect(cpu[r: 21] >> 24 == 0x0B) // one store shifted the second check's bits down
    // Pixels 0, 1 and 3 written: the least significant pixel is last on the bus.
    #expect(bus.longRead(at: 0x2000) == 0x1111_0000 && bus.longRead(at: 0x2004) == 0x3333_4444)
    #expect(bus.longRead(at: 0x2008) == 0x1111_0000 && bus.longRead(at: 0x200C) == 0x3333_4444)
    #expect(cpu[r: 22] >> 24 == 0)
    // With 8-bit pixels and a full mask the whole register is stored.
    (cpu, bus) = machine(Asm.li(0x2000, 2) + [Asm.orh(0xFF00, 0, 3), Asm.stc(3, .psr), Asm.pstd(10, 0, 2) | 1, Asm.nop], bigEndian: true)
    cpu[f: 10] = 0x3333_4444; cpu[f: 11] = 0x1111_2222
    step(&cpu, &bus, 6)
    #expect(bus.longRead(at: 0x2000) == 0x1111_2222 && bus.longRead(at: 0x2004) == 0x3333_4444)
    #expect(cpu[.psr] >> 24 == 0)
}

@Test func dualInstructionMode() {
    // A floating-point instruction with the D bit starts dual mode after the next pair;
    // one without it ends dual mode the same way. d.fnop keeps the mode it is met in.
    let dualAdd = Asm.fp(0x30, 2, 3, 4, Asm.ss | Asm.dual)
    let program: [UInt32] = [
        Asm.nop, Asm.nop,
        dualAdd, Asm.addui(1, 5, 5),                        // $1008: announces dual mode
        Asm.fnop | Asm.dual, Asm.addui(1, 5, 5),            // $1010: the pair in between
        Asm.fp(0x30, 4, 3, 6, Asm.ss), Asm.addui(1, 5, 5),  // $1018: dual; announces the end
        Asm.fnop, Asm.addui(1, 5, 5),                       // $1020: the pair in between
        Asm.addui(1, 5, 5), Asm.addui(1, 5, 5),             // $1028: single again
    ]
    var (cpu, bus) = machine(program)
    cpu[.fsr] = 0
    cpu[f: 2] = single(1); cpu[f: 3] = single(2)
    step(&cpu, &bus, 2)
    step(&cpu, &bus, 2)
    #expect(cpu.mode == ModeSchedule(dual: true) && cpu.pc == 0x1010 && cpu[f: 4] == single(3) && cpu[r: 5] == 1)
    step(&cpu, &bus, 2)
    #expect(cpu.mode == ModeSchedule(dual: true, pairsOwed: 1) && cpu[r: 5] == 2)
    step(&cpu, &bus, 2)
    #expect(cpu.mode == ModeSchedule(dual: true) && cpu[f: 6] == single(5) && cpu[r: 5] == 3)
    step(&cpu, &bus, 2)
    #expect(!cpu.mode.dual && cpu.pc == 0x1028 && cpu[r: 5] == 4)
    step(&cpu, &bus, 2)
    #expect(cpu[r: 5] == 6)
    // d.fnop outside dual mode does not start it.
    (cpu, bus) = machine([Asm.fnop | Asm.dual, Asm.nop, Asm.nop, Asm.nop])
    step(&cpu, &bus, 2)
    #expect(!cpu.mode.dual)
}

@Test func delayedBranchInDualMode() {
    // In dual mode the branch is the core half of its pair and the delay slot is the
    // whole next pair.
    let dualAdd = Asm.fp(0x30, 2, 3, 4, Asm.ss | Asm.dual)
    let program: [UInt32] = [
        dualAdd, Asm.nop,                                   // $1000
        Asm.fnop | Asm.dual, Asm.nop,                       // $1008
        Asm.fnop | Asm.dual, Asm.call(6),                   // $1010: call $1030 from $1014
        Asm.fp(0x30, 2, 3, 6, Asm.ss | Asm.dual), Asm.addui(1, 5, 5), // $1018: delay pair
        Asm.addui(1, 7, 7), Asm.addui(1, 7, 7),             // $1020: skipped
        Asm.addui(1, 7, 7), Asm.addui(1, 7, 7),
        Asm.fnop | Asm.dual, Asm.addui(1, 8, 8),            // $1030
    ]
    var (cpu, bus) = machine(program)
    cpu[.fsr] = 0
    cpu[f: 2] = single(1); cpu[f: 3] = single(2)
    step(&cpu, &bus, 2)
    step(&cpu, &bus, 2)
    #expect(cpu.mode == ModeSchedule(dual: true, pairsOwed: 1))
    step(&cpu, &bus, 4)
    #expect(cpu.pc == 0x1030 && cpu[f: 6] == single(3) && cpu[r: 5] == 1 && cpu[r: 7] == 0)
    #expect(cpu[r: 1] == 0x1020) // the pair after the delay pair
    #expect(cpu.mode == ModeSchedule(dual: true, pairsOwed: 1))
    step(&cpu, &bus, 2)
    #expect(cpu[r: 8] == 1)
}

// The last registers: a double in f31 has no upper half, and a quad from f30 or f29
// reaches past f31, where nothing is loaded and zeros are stored.
@Test func floatLoadsAndStoresAtTheLastRegisters() {
    let program = Asm.li(0x2000, 2) + [
        Asm.fld(0, 2, 31, size: 8), Asm.nop,                        // fld.d f31
        Asm.fld(16, 2, 28, size: 16), Asm.fst(28, 32, 2, size: 16), // fld.q f28: f28–f31, and fst.q
        Asm.fld(16, 2, 30, size: 16),   // fld.q f30: f30, f31 and no more
        Asm.fst(30, 48, 2, size: 16),   // fst.q f30: two registers and two zeros
        Asm.fst(31, 64, 2, size: 8),    // fst.d f31: one register and a zero
        Asm.nop,
    ]
    var (cpu, bus) = machine(program, bigEndian: true)
    for index in 0..<4 { bus.writeLong(0x0101_0101 * UInt32(index + 1), at: 0x2010 + UInt32(index * 4)) }
    bus.writeLong(0xAAAA_AAAA, at: 0x2000)
    bus.writeLong(0xBBBB_BBBB, at: 0x2004)
    for address in stride(from: UInt32(0x2030), to: 0x2048, by: 4) { bus.writeLong(0xFFFF_FFFF, at: address) }
    step(&cpu, &bus, 4)
    #expect(cpu[f: 31] == 0xBBBB_BBBB && cpu[f: 30] != 0xAAAA_AAAA)
    step(&cpu, &bus, 2)
    // The upper long of each 64 bits is the first on the bus.
    #expect(cpu[f: 28] == 0x0202_0202 && cpu[f: 29] == 0x0101_0101 && cpu[f: 30] == 0x0404_0404 && cpu[f: 31] == 0x0303_0303)
    #expect((0..<4).allSatisfy { bus.longRead(at: 0x2020 + UInt32($0 * 4)) == 0x0101_0101 * UInt32($0 + 1) })
    step(&cpu, &bus, 4)
    #expect(cpu[f: 30] == 0x0202_0202 && cpu[f: 31] == 0x0101_0101 && cpu[f: 28] == 0x0202_0202)
    #expect(bus.longRead(at: 0x2030) == 0x0101_0101 && bus.longRead(at: 0x2034) == 0x0202_0202)
    #expect(bus.longRead(at: 0x2038) == 0 && bus.longRead(at: 0x203C) == 0)
    #expect(bus.longRead(at: 0x2040) == 0 && bus.longRead(at: 0x2044) == 0x0101_0101)
    #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0)
}
