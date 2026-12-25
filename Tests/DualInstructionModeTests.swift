import Testing
@testable import i860Xp

/// Dual-instruction mode, from section 6.8 and its two subsections.
@Suite struct DualInstructionModeTests {
    /// A floating-point instruction with the D bit, which is what asks for the mode.
    static func dual(_ destination: Int = 4) -> UInt32 {
        Asm.fp(0x30, 2, 3, destination, Asm.ss | Asm.dual)
    }
    /// The same without it, which is what gives the mode up.
    static func single(_ destination: Int = 4) -> UInt32 {
        Asm.fp(0x30, 2, 3, destination, Asm.ss)
    }

    /// "If the i860 microprocessor is executing in single-instruction mode and
    /// encounters a floating-point instruction with the D-bit set, one more 32-bit
    /// instruction is executed before dual-mode execution begins."
    @Test func entryTakesOneMoreInstruction() {
        var (cpu, bus) = machine([Self.dual(), Asm.nop, Self.dual(), Asm.nop,
                                  Self.dual(), Asm.nop, Asm.nop, Asm.nop])
        #expect(!cpu.mode.dual)
        step(&cpu, &bus, 2)                      // the d.fp-op and the one more
        #expect(cpu.mode.dual, "dual mode begins with the pair after it")
    }

    /// "If the i860 microprocessor is executing in dual-instruction mode and a
    /// floating-point instruction is encountered with a clear D-bit, then one more
    /// pair of instructions is executed before resuming single-instruction mode."
    @Test func exitTakesOneMorePair() {
        var (cpu, bus) = machine([
            Self.dual(), Asm.nop,                // ask
            Self.dual(), Asm.nop,                // in dual mode from here
            Self.single(), Asm.nop,              // give it up: this pair still runs dual
            Asm.fnop, Asm.nop,                   // and one more pair does
            Asm.nop, Asm.nop, Asm.nop, Asm.nop
        ])
        step(&cpu, &bus, 4)
        #expect(cpu.mode.dual, "in dual mode")
        step(&cpu, &bus, 2)                      // the pair whose D bit is clear
        #expect(cpu.mode.dual, "still dual for one more pair")
        step(&cpu, &bus, 2)
        #expect(!cpu.mode.dual, "and then single again")
    }

    /// Section 6.8.1 rule 1: "if one of the branch-on-condition instructions bc or bnc
    /// is paired with a floating-point compare, the branch tests the value of the
    /// condition code prior to the compare."
    @Test func aBranchPairedWithACompareSeesTheOlderConditionCode() {
        // pfgt will set CC — the branch beside it must not see that.
        let compare = Asm.fp(0x34, 2, 3, 8, Asm.piped | Asm.dual)     // pfgt.ss, D set
        var (cpu, bus) = machine([
            Self.dual(), Asm.nop,
            Self.dual(), Asm.nop,
            compare, Asm.bc(2),                  // the pair under test
            Asm.nop, Asm.nop,
            Asm.addui(7, 0, 9), Asm.nop,         // the branch's target
            Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(9.0).bitPattern        // 9 > 1, so the compare sets CC
        cpu[f: 3] = Float(1.0).bitPattern
        cpu[.psr] = 0                            // but CC is clear beforehand
        step(&cpu, &bus, 4)
        #expect(cpu.mode.dual)
        step(&cpu, &bus, 2)
        #expect(cpu[.psr] & 4 != 0, "the compare set CC")
        #expect(cpu.pc == 0x1018, "and the branch beside it did not take it")
    }

    /// Rule 5: "when the core instruction sets CC and the floating-point instruction
    /// is pfgt, pfle or pfeq, CC is set according to the result of the pfgt, pfle or
    /// pfeq." The compare wins, whichever way round the two would have left it.
    @Test func theCompareWinsOverACoreInstructionsConditionCode() {
        let compare = Asm.fp(0x35, 2, 3, 8, Asm.piped | Asm.dual)     // pfeq.ss
        var (cpu, bus) = machine([
            Self.dual(), Asm.nop,
            Self.dual(), Asm.nop,
            compare, Asm.rrr(0x38, 5, 6, 7),     // pfeq | or r5, r6, r7 (which sets CC)
            Asm.nop, Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(1.0).bitPattern        // equal, so pfeq sets CC
        cpu[r: 5] = 1; cpu[r: 6] = 2             // or gives 3, so it would clear CC
        step(&cpu, &bus, 6)
        #expect(cpu[r: 7] == 3, "the core instruction ran")
        #expect(cpu[.psr] & 4 != 0, "but CC is the compare's answer, not its own")
    }

    /// Rules 2 and 3 pin the order the two halves run in. Rule 2: "if an ixfr, fld, or
    /// pfld loads the same register as a source operand in the floating-point
    /// instruction, the floating-point instruction references the register value
    /// before the load updates it."
    @Test func theFloatingPointHalfReadsBeforeTheCoreHalfLoads() {
        let add = Asm.fp(0x30, 2, 3, 4, Asm.ss | Asm.dual)            // f4 = f2 + f3
        var (cpu, bus) = machine([
            Self.dual(9), Asm.nop,
            Self.dual(9), Asm.nop,
            add, Asm.fld(0x40, 7, 2, size: 4),   // the pair: the load writes f2
            Asm.nop, Asm.nop, Asm.nop, Asm.nop
        ])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern
        cpu[r: 7] = 0
        bus.writeLittleLong(Float(100.0).bitPattern, at: 0x40)
        step(&cpu, &bus, 6)
        #expect(cpu[f: 2] == Float(100.0).bitPattern, "the load happened")
        #expect(cpu[f: 4] == Float(3.0).bitPattern, "but the add used the value before it")
    }

    /// "Because it is a core instruction, d.fnop cannot be used to initiate entry into
    /// dual-instruction mode" — though it holds the mode open once there, which is
    /// what it is for.
    @Test func dualFnopCannotOpenTheModeButHoldsIt() {
        let dualFnop = Asm.fnop | Asm.dual
        var (cpu, bus) = machine([dualFnop, Asm.nop, dualFnop, Asm.nop,
                                  dualFnop, Asm.nop, Asm.nop, Asm.nop])
        step(&cpu, &bus, 6)
        #expect(!cpu.mode.dual, "three d.fnops in single mode leave it in single mode")

        (cpu, bus) = machine([Self.dual(), Asm.nop, Self.dual(), Asm.nop,
                              dualFnop, Asm.nop, dualFnop, Asm.nop,
                              Asm.nop, Asm.nop])
        step(&cpu, &bus, 4)
        #expect(cpu.mode.dual)
        step(&cpu, &bus, 4)
        #expect(cpu.mode.dual, "and inside the mode they hold it open")
    }

    /// Section 7.2 step 8: "in dual-instruction mode, the address in fir is that of the
    /// floating-point half of the dual instruction" — which is the pair's own address,
    /// not the core instruction's.
    @Test func firNamesTheFloatingPointHalf() {
        var (cpu, bus) = machine([
            Self.dual(), Asm.nop,
            Self.dual(), Asm.nop,
            Asm.fnop, Asm.trap,                  // the core half traps
            Asm.nop, Asm.nop, Asm.nop, Asm.nop
        ])
        step(&cpu, &bus, 4)
        #expect(cpu.mode.dual)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[.fir] == 0x1010, "the pair's address, not the trap's own 0x1014")
    }
    @Test func isolatedDualPairAndRenewedExitRequest() {
        var (cpu, bus) = machine([
            Self.dual(), Asm.nop,
            Self.single(), Asm.nop,
            Self.single(), Asm.nop,
            Self.dual(), Asm.nop,
            Self.dual(), Asm.nop,
            Self.single(), Asm.nop,
            Self.dual(), Asm.nop,
            Self.single(), Asm.nop,
            Self.single(), Asm.nop
        ])
        // Figure 6-11's isolated pair, then an exit cancelled by a renewed D bit.
        for expected in [true, false, false, true, true, true, true, true, false] {
            step(&cpu, &bus, 2)
            #expect(cpu.mode.dual == expected)
        }
    }

    /// A redirect to a high word leaves the switch for the instruction there to complete.
    @Test func theSwitchWaitsForTheCompanionAfterRedirect() {
        var (cpu, bus) = machine([Asm.nop, Asm.nop, Asm.nop, Asm.nop])
        cpu.mode = ModeSchedule(pairsOwed: 1)
        cpu.pc = 0x1004
        cpu.cycle(memory: &bus)
        #expect(cpu.mode == ModeSchedule(dual: true))
    }

    /// §7.2: "The trap handler begins execution in single-instruction mode."
    @Test func theHandlerStartsInSingleMode() {
        var (cpu, bus) = machine([Self.dual(), Asm.nop, Self.dual(), Asm.trap])
        bus.load([Asm.addui(1, 9, 9), Asm.addui(1, 9, 9)], at: 0xFFFF_FF00)
        step(&cpu, &bus, 3)                      // the trap's companion is not executed
        #expect(cpu.pc == 0xFFFF_FF00 && !cpu.mode.dual && cpu.psr(Consts.psrDIM))
        let before = cpu.executed
        cpu.cycle(memory: &bus)
        #expect(cpu.executed == before + 1 && cpu[r: 9] == 1)
    }

    /// DS is set by a trap "during the instruction before dual-instruction mode is entered". The
    /// D-bit instruction itself is followed by one more in single mode, so there it is clear.
    @Test(arguments: [false, true]) func delayedSwitchMarksTheInstructionBeforeTheSwitch(companion: Bool) {
        var (cpu, bus) = machine([Self.dual(), Asm.trap])
        if !companion {                          // a signalling operand faults the fadd itself
            cpu[f: 2] = 0x7F80_0001
            cpu[.fsr] = Consts.fsrFTE
        }
        step(&cpu, &bus, companion ? 2 : 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.fir] == (companion ? 0x1004 : 0x1000))
        #expect(cpu.psr(Consts.psrDS) == companion && !cpu.psr(Consts.psrDIM))
    }
}
