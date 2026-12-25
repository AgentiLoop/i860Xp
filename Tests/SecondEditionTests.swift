import Testing
@testable import i860Xp

/// Facts this package had to settle by measurement or inference from the December
/// 1989 manual, checked against the May 1991 edition — a second source, and for two
/// of them the only other one there is.
@Suite struct SecondEditionTests {

    /// Table 7-1 of the later edition prints what the earlier one's Table 5-1 has
    /// damaged in the scan: "db (Data Breakpoint) 3 **Yes**". The ink measurement
    /// that settled it in the first place said the same.
    @Test func theDataBreakpointIsWriteProtectedInUserMode() {
        var (cpu, bus) = machine(Asm.li(0xFFFF_FFFF, 4) + [
            Asm.addui(0x40, 0, 11), Asm.stc(11, .psr),      // enter user mode
            Asm.stc(4, .db), Asm.ldc(.db, 5), Asm.nop, Asm.nop
        ])
        cpu[.db] = 0x0BAD_F00D
        step(&cpu, &bus, 8)
        #expect(cpu[r: 5] == 0x0BAD_F00D)
    }

    /// The same table confirms the rest of the row, including the one register that
    /// is not protected.
    @Test func theFloatingPointStatusIsTheOneExceptionTheTableAllows() {
        var (cpu, bus) = machine(Asm.li(0xFFFF_FFFF, 4) + [
            Asm.addui(0x40, 0, 11), Asm.stc(11, .psr),
            Asm.stc(4, .fsr), Asm.ldc(.fsr, 5), Asm.nop, Asm.nop
        ])
        cpu[.fsr] = 0
        step(&cpu, &bus, 8)
        #expect(cpu[r: 5] == 0x003E_01EF, "user mode may write the fsr")
    }

    /// "In single-instruction mode, using a ld.c instruction to read the fir anytime
    /// except the first time after a trap saves in idest the address of the ld.c
    /// instruction; in dual-instruction mode, the address of its floating-point
    /// companion (address of the ld.c - 4) is saved." The second half of that
    /// sentence is in the 1991 edition only.
    @Test func firReadsTheCompanionsAddressInDualMode() {
        // Single-instruction mode first: the address of the ld.c itself.
        var (cpu, bus) = machine([Asm.ldc(.fir, 2), Asm.ldc(.fir, 3), Asm.nop, Asm.nop])
        step(&cpu, &bus, 2)
        #expect(cpu[r: 2] == 0x1000 && cpu[r: 3] == 0x1004)

        // Now in dual-instruction mode, where the ld.c is the core half of a pair and
        // its floating-point companion sits one word below it.
        let enter = Asm.fp(0x30, 0, 0, 0, Asm.ss | Asm.dual)    // fadd with D set
        (cpu, bus) = machine([
            enter, Asm.nop,                       // the pair that asks for dual mode
            enter, Asm.nop,                       // and the one that confirms it
            Asm.fnop, Asm.ldc(.fir, 4),           // the pair under test: fnop | ld.c
            Asm.fnop, Asm.nop, Asm.fnop, Asm.nop
        ])
        step(&cpu, &bus, 6)
        #expect(cpu.mode.dual, "the processor reached dual-instruction mode")
        #expect(cpu[r: 4] == 0x1010, "the companion's address, not the ld.c's 0x1014")
    }

    /// Both editions give KNF the same way, so the reading cycle three fixed stands:
    /// "the next floating-point instruction is suppressed (except that its
    /// dual-instruction mode bit is interpreted)".
    @Test func knfReadsTheDualBitOfWhatItKills() {
        // Dual-instruction mode is asked for by the D bit of a floating-point
        // instruction and arrives a pair later, so two are needed — and the first of
        // them is the one KNF kills. (`fnop` is no use here: it is `shrd r0, r0, r0`,
        // a core instruction, and carries no D bit of its own.)
        let killed = Asm.fp(0x30, 2, 3, 4, Asm.ss | Asm.dual)   // suppressed, but D counts
        let follower = Asm.fp(0x30, 2, 3, 6, Asm.ss | Asm.dual)
        var (cpu, bus) = machine([killed, Asm.nop, follower, Asm.nop,
                                  follower, Asm.nop, Asm.nop, Asm.nop])
        cpu[f: 2] = Float(1.0).bitPattern
        cpu[f: 3] = Float(2.0).bitPattern
        cpu[.psr] = 1 << 15                       // KNF
        step(&cpu, &bus, 4)
        #expect(cpu[f: 4] == 0, "the instruction was killed")
        #expect(cpu.mode.dual, "but its dual-instruction bit was read all the same")
    }
}
