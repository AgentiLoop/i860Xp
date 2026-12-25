import Testing
@testable import i860Xp

/// KNF, from the psr's description in Chapter 3: "when KNF (Kill Next Floating-Point
/// Instruction) is set, the next floating-point instruction is suppressed (except that
/// its dual-instruction mode bit is interpreted) … KNF is automatically reset by the
/// i860 microprocessor when the instruction has been successfully bypassed. It is
/// possible that the core instruction may cause a trap when the floating-point
/// instruction is suppressed. In this case KNF remains set, permitting retry of the
/// core instruction."
@Suite struct KillNextFloatingPointTests {
    static let KNF: UInt32 = 1 << 15

    /// One floating-point instruction is bypassed, and only one: KNF goes with it.
    @Test func oneInstructionIsBypassed() {
        var (cpu, bus) = machine([
            Asm.fp(0x30, 2, 3, 4, Asm.ss),      // fadd.ss f2,f3,f4 — suppressed
            Asm.fp(0x30, 2, 3, 5, Asm.ss),      // fadd.ss f2,f3,f5 — executed
            Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern
        cpu[.psr] = Self.KNF
        step(&cpu, &bus, 2)
        #expect(cpu[f: 4] == 0, "the first was killed")
        #expect(cpu[f: 5] == Float(3.0).bitPattern, "the second was not")
        #expect(cpu[.psr] & Self.KNF == 0, "KNF resets itself")
    }

    /// The delay slot of a branch in the same pair still runs. KNF was spent on the
    /// floating-point instruction beside the branch; the slot is a core instruction
    /// and has nothing to do with it.
    @Test func theShadowAfterASuppressedInstructionStillRuns() {
        var (cpu, bus) = machine([
            Asm.fp(0x30, 2, 3, 4, Asm.ss),      // suppressed by KNF
            Asm.br(2),                          // branch: its delay slot is next
            Asm.addui(7, 0, 5),                 // the delay slot — must execute
            Asm.nop,
            Asm.addui(9, 0, 6), Asm.nop         // the target
        ])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern
        cpu[.psr] = Self.KNF
        step(&cpu, &bus, 3)
        #expect(cpu[f: 4] == 0, "the floating-point instruction was killed")
        #expect(cpu[r: 5] == 7, "the delay slot ran")
        #expect(cpu[.psr] & Self.KNF == 0, "and KNF is spent")
    }

    /// A floating-point instruction *in* a delay slot is the one KNF kills, if KNF is
    /// still set when it gets there.
    @Test func aFloatingPointShadowIsKilledInstead() {
        var (cpu, bus) = machine([
            Asm.br(2),                          // the branch is first this time
            Asm.fp(0x30, 2, 3, 4, Asm.ss),      // its delay slot: suppressed
            Asm.nop, Asm.nop,
            Asm.addui(9, 0, 6), Asm.nop         // the target
        ])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern
        cpu[.psr] = Self.KNF
        step(&cpu, &bus, 2)
        #expect(cpu[f: 4] == 0)
        #expect(cpu[.psr] & Self.KNF == 0)
    }
}
