import Testing
@testable import i860Xp

/// Which control registers a user-mode `st.c` may write, from Table 5-1 of section
/// 5.12: "some registers or parts of registers are write-protected when the U-bit in
/// the psr is set. A store to those registers or bits is ignored when the i860
/// microprocessor is in user mode."
///
/// | register | user-mode write-protected |
/// |---|---|
/// | fir | cannot be written at all |
/// | psr | the listed bits only |
/// | dirbase | yes |
/// | db | yes |
/// | fsr | no |
/// | epsr | yes |
///
/// The db row of the printed table is damaged in the scan — its text layer reads
/// `,I,t:::~` — so it was measured instead: at 600 dpi the cell's ink spans x 31…140,
/// against 30…138 for the "Yes" of dirbase and 36…116 for the "No" of fsr.
@Suite struct ControlRegisterProtectionTests {

    /// Runs `st.c r4, register` in user mode with r4 all ones, and says what the
    /// register held afterwards.
    static func userStore(_ register: i860Xp.ControlRegister, after setup: UInt32) -> UInt32 {
        var (cpu, bus) = machine(Asm.li(0xFFFF_FFFF, 4) + [
            Asm.addui(0x40, 0, 11), Asm.stc(11, .psr),      // enter user mode
            Asm.stc(4, register), Asm.ldc(register, 5), Asm.nop, Asm.nop
        ])
        cpu[register] = setup
        step(&cpu, &bus, 8)
        return cpu[r: 5]
    }

    @Test func dirbaseIsProtected() {
        #expect(Self.userStore(.dirbase, after: 0x1234_5000) == 0x1234_5000)
    }

    @Test func theDataBreakpointIsProtected() {
        #expect(Self.userStore(.db, after: 0x0BAD_F00D) == 0x0BAD_F00D)
    }

    @Test func theExtendedStatusIsProtected() {
        #expect(Self.userStore(.epsr, after: 0x0004_0701) == 0x0004_0701)
    }

    /// The fsr is the one register the table marks "No".
    @Test func theFloatingPointStatusIsNotProtected() {
        #expect(Self.userStore(.fsr, after: 0) == 0x003E_01EF)
    }

    /// Supervisor mode may write all of them — the same stores, with U clear.
    @Test func supervisorModeWritesThemAll() {
        var (cpu, bus) = machine(Asm.li(0x1234_5000, 4) + [
            Asm.stc(4, .dirbase), Asm.ldc(.dirbase, 5),
            Asm.stc(4, .db), Asm.ldc(.db, 6), Asm.nop, Asm.nop
        ])
        step(&cpu, &bus, 10)
        #expect(cpu[r: 5] == 0x1234_5000)
        #expect(cpu[r: 6] == 0x1234_5000)
    }
}

/// CS8 is set by hardware at RESET; software may clear it but not set it (manual page 3-7;
/// data book 240874-001 §2.2.6), on both models.
@Test(arguments: [i860XpModel.n10, .n11]) func softwareCanClearCS8ButNotSetIt(model: i860XpModel) {
    var (cpu, bus) = machine([Asm.ori(0x80, 0, 2), Asm.stc(2, .dirbase), Asm.ldc(.dirbase, 3), Asm.nop])
    if model == .n11 { cpu.reset(interruptPin: false, model: .n11); cpu.pc = 0x1000 }
    step(&cpu, &bus, 3)
    #expect(cpu[r: 3] & Consts.dirbaseCS8 == 0)
    var booting = i860Xp(model: model)
    booting.reset()                                    // INT high at RESET: CS8 set
    booting[r: 2] = 0x80
    booting.storeControl(Asm.stc(2, .dirbase))
    #expect(booting[.dirbase] & Consts.dirbaseCS8 != 0)
    booting.storeControl(Asm.stc(0, .dirbase))
    #expect(booting[.dirbase] & Consts.dirbaseCS8 == 0)
    booting.storeControl(Asm.stc(2, .dirbase))
    #expect(booting[.dirbase] & Consts.dirbaseCS8 == 0)
}
