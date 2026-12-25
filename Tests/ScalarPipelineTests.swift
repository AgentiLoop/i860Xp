import Testing
@testable import i860Xp

/// Section 6.2.4, "Transition between Scalar and Pipelined Operations" — a rule
/// Appendix A never mentions, which is why this core did not have it.
///
/// "When a scalar operation is executed in the adder, multiplier, or graphics unit, it
/// passes through all stages of the pipeline; therefore, any unstored results in the
/// affected pipeline are lost … After a scalar operation, the values of all pipeline
/// stages of the affected unit (except the last) are undefined."
@Suite struct ScalarPipelineTests {

    /// Three pipelined adds fill the adder; a scalar add then throws away what they
    /// left, and the next pipelined add delivers the scalar's result rather than the
    /// first pipelined one's.
    @Test func aScalarAddEmptiesTheAdder() {
        let piped = Asm.fp(0x30, 2, 3, 8, Asm.ss | Asm.piped)     // pfadd.ss f2,f3,f8
        let scalar = Asm.fp(0x30, 4, 5, 9, Asm.ss)                // fadd.ss f4,f5,f9
        let drain = Asm.fp(0x30, 6, 6, 10, Asm.ss | Asm.piped)    // pfadd to read it back
        var (cpu, bus) = machine([piped, Asm.nop, piped, Asm.nop, piped, Asm.nop,
                                  scalar, Asm.nop, drain, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern        // the pipelined adds make 3
        cpu[f: 4] = Float(10.0).bitPattern
        cpu[f: 5] = Float(20.0).bitPattern       // the scalar add makes 30
        cpu[f: 6] = Float(0.0).bitPattern
        step(&cpu, &bus, 6)                      // three pipelined adds: the pipe is full
        #expect(cpu[f: 9] == 0)
        step(&cpu, &bus, 2)                      // the scalar add
        #expect(cpu[f: 9] == Float(30.0).bitPattern, "it wrote its own destination")
        step(&cpu, &bus, 2)                      // and now drain the adder
        #expect(cpu[f: 10] == Float(30.0).bitPattern,
                "the last stage holds the scalar result, not the pipelined 3")
    }

    /// The same for the multiplier.
    @Test func aScalarMultiplyEmptiesTheMultiplier() {
        let piped = Asm.fp(0x20, 2, 3, 8, Asm.ss | Asm.piped)
        let scalar = Asm.fp(0x20, 4, 5, 9, Asm.ss)
        let drain = Asm.fp(0x20, 6, 6, 10, Asm.ss | Asm.piped)
        var (cpu, bus) = machine([piped, Asm.nop, piped, Asm.nop, piped, Asm.nop,
                                  scalar, Asm.nop, drain, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = Float(3.0).bitPattern
        cpu[f: 3] = Float(3.0).bitPattern        // 9 from the pipelined multiplies
        cpu[f: 4] = Float(5.0).bitPattern
        cpu[f: 5] = Float(5.0).bitPattern        // 25 from the scalar one
        cpu[f: 6] = Float(1.0).bitPattern
        step(&cpu, &bus, 8)
        #expect(cpu[f: 9] == Float(25.0).bitPattern)
        step(&cpu, &bus, 2)
        #expect(cpu[f: 10] == Float(25.0).bitPattern,
                "the scalar result, not the 9 the pipeline was holding")
    }

    /// And the graphics unit, which is one stage deep.
    @Test func aScalarGraphicsOperationEmptiesTheGraphicsUnit() {
        let piped = Asm.fp(0x49, 2, 4, 8, Asm.dd | Asm.piped)     // pfiadd.dd
        let scalar = Asm.fp(0x49, 6, 6, 9, Asm.dd)                // fiadd.dd
        let drain = Asm.fp(0x49, 0, 0, 10, Asm.dd | Asm.piped)
        var (cpu, bus) = machine([piped, Asm.nop, scalar, Asm.nop, drain, Asm.nop,
                                  Asm.nop, Asm.nop])
        cpu[f: 2] = 0x1111; cpu[f: 3] = 0
        cpu[f: 4] = 0x2222; cpu[f: 5] = 0        // the pipelined add makes 0x3333
        cpu[f: 6] = 0x4444; cpu[f: 7] = 0        // the scalar one makes 0x8888
        step(&cpu, &bus, 4)
        #expect(cpu[f: 9] == 0x8888)
        step(&cpu, &bus, 2)
        #expect(cpu[f: 10] == 0x8888, "the scalar result, not the 0x3333 behind it")
    }

    /// "Note that the pfld pipeline is not affected by scalar fld and ld instructions."
    @Test func aScalarLoadLeavesTheLoadPipeAlone() {
        let piped = Asm.fld(0x40, 7, 8, size: 4, piped: true)     // pfld.l
        let scalar = Asm.fld(0x50, 7, 9, size: 4)                 // fld.l
        var (cpu, bus) = machine([piped, Asm.nop, piped, Asm.nop, piped, Asm.nop,
                                  scalar, Asm.nop, piped, Asm.nop, Asm.nop, Asm.nop])
        cpu[r: 7] = 0
        bus.writeLittleLong(0xAAAA_BBBB, at: 0x40)
        bus.writeLittleLong(0xCCCC_DDDD, at: 0x50)
        step(&cpu, &bus, 6)                      // three pipelined loads fill the pipe
        step(&cpu, &bus, 2)                      // a scalar load, which must not disturb it
        #expect(cpu[f: 9] == 0xCCCC_DDDD, "the scalar load loaded")
        step(&cpu, &bus, 2)
        #expect(cpu[f: 8] == 0xAAAA_BBBB,
                "and the load pipe still delivers what the pfld three before it fetched")
    }
}

/// fxfr is a scalar graphics operation, which section 6.7 says in so many words:
/// "this scalar instruction is performed by the graphics unit. When it is executed,
/// the result in the graphics-unit pipeline is lost." Appendix D says it more quietly,
/// by listing fxfr under G.
@Suite struct TransferToIntegerTests {

    /// The transfer itself: the bits of a floating-point register, unconverted.
    @Test func itMovesTheBits() {
        var (cpu, bus) = machine([Asm.fxfr(4, 9), Asm.nop, Asm.nop])
        cpu[f: 4] = Float(-2.5).bitPattern
        step(&cpu, &bus, 1)
        #expect(cpu[r: 9] == Float(-2.5).bitPattern, "no conversion, just the bits")
    }

    /// And what it costs: a pipelined graphics result waiting in the unit is gone.
    @Test func itEmptiesTheGraphicsPipeline() {
        let piped = Asm.fp(0x49, 2, 4, 8, Asm.dd | Asm.piped)      // pfiadd.dd
        let drain = Asm.fp(0x49, 0, 0, 10, Asm.dd | Asm.piped)
        // Without the transfer, the pipelined result comes back out.
        var (cpu, bus) = machine([piped, Asm.nop, drain, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = 0x1111; cpu[f: 3] = 0
        cpu[f: 4] = 0x2222; cpu[f: 5] = 0
        step(&cpu, &bus, 4)
        #expect(cpu[f: 10] == 0x3333, "the graphics unit was holding it")

        // With an fxfr in between, it is lost.
        (cpu, bus) = machine([piped, Asm.nop, Asm.fxfr(6, 9), Asm.nop,
                              drain, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = 0x1111; cpu[f: 3] = 0
        cpu[f: 4] = 0x2222; cpu[f: 5] = 0
        cpu[f: 6] = 0xFEED
        step(&cpu, &bus, 6)
        #expect(cpu[r: 9] == 0xFEED, "the transfer happened")
        #expect(cpu[f: 10] == 0, "and took the graphics result with it")
    }
}
