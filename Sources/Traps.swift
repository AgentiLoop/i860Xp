// Lock/unlock interlock machine with its watchdog, trap entry and bus-lock release,
// return-from-trap mode restore and the unrecognised-instruction trap.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   section 7.2 (trap entry and return); section 5.14 and page 3-6 (lock, unlock and the bus
//   lock); Appendix A (trap).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   §7.2      trap entry in the manual's order: PU <- U, PIM <- IM, U and IM cleared; DIM set in dual
//             mode; DS set when the mode changes with the next instruction; fir; BL cleared; then
//             execution at 0xFFFFFF00 in single-instruction mode (enterTrap).
//   §7.2.2    fir takes no further address until ld.c has read it (firUnread).
//   page 3-6  a trap in a locked sequence clears BL and sets epsr IL (releaseBusLock).
//   §5.14     lock sets BL, unlock clears it, and the next load or store ends the sequence
//             (three states); a second lock or an unmatched unlock is ignored; the watchdog
//             faults with IT after 30-33 instructions (watchLock).
//   §4.2.4.6, §7.2.3  bri restores the saved modes when a trap bit is set (leaveTrap).
//   Appendix A  an unrecognised instruction sets IT, as trap does (unrecognized).
// N11 rules, by section of data book 240874-001:
//   §2.2.4  DI and AI at trap entry; §2.2.6 traps clear BL.

@usableFromInline enum TrapUnit {

    // MARK: interlock — none → locked (lock) → unlocked (unlock) → none (next data access)

    @inlinable static func beginInterlock(_ cpu: inout i860Xp) {
        guard case .none = cpu.lockState else { return }
        cpu.c[.dirbase] |= Consts.dirbaseBL
        cpu.lockState = .locked
        cpu.lockedAt = cpu.executed
    }

    @inlinable static func endInterlock(_ cpu: inout i860Xp) {
        guard case .locked = cpu.lockState else { return }
        cpu.c[.dirbase] &= ~Consts.dirbaseBL
        cpu.lockState = .unlocked
    }

    @inlinable @inline(__always) static func finishLockStep(_ cpu: inout i860Xp) {
        if case .unlocked = cpu.lockState { cpu.lockState = .none }
    }

    /// §7.3: a sequence still open when the limit of instructions has followed its lock is an
    /// instruction fault. The limit counts instructions, so a dual pair counts twice.
    @inlinable static func watchLock(_ cpu: inout i860Xp) {
        guard cpu.lockState != .none, cpu.executed &- cpu.lockedAt >= Consts.lockStepLimit else { return }
        raise(&cpu, Consts.psrIT)
        enterTrap(&cpu, cpu.pc)
    }

    // MARK: trap entry

    /// Abandons the instruction being issued and records why in psr.
    @inlinable @inline(__always) static func raise(_ cpu: inout i860Xp, _ cause: UInt32) {
        cpu.setPSR(cause, true)
        cpu.completion = .trapped
    }

    /// Transfers to the trap handler, in the order of 240875-001 §10.1. The cause bits (step 7)
    /// are already set by whoever raised the trap.
    @inlinable static func enterTrap(_ cpu: inout i860Xp, _ trapped: UInt32) {
        let old = cpu.c[.psr]
        var psr = old & ~(Consts.psrPU | Consts.psrPIM | Consts.psrU | Consts.psrIM | Consts.psrDIM | Consts.psrDS)
        if old & Consts.psrU != 0 { psr |= Consts.psrPU }          // 1, 3
        if old & Consts.psrIM != 0 { psr |= Consts.psrPIM }        // 2, 4
        if cpu.mode.dual { psr |= Consts.psrDIM }                  // 5
        if cpu.mode.switchesNext { psr |= Consts.psrDS }           // 6
        cpu.c[.psr] = psr
        N11Features.markTrap(&cpu)                                 // 7: DI and AI
        // 8, and §10.1.2: until the handler has read fir once, it does not take another address.
        if !cpu.firUnread {
            cpu.c[.fir] = trapped
            cpu.firUnread = true
        }
        releaseBusLock(&cpu)
        // "The trap handler begins execution in single-instruction mode."
        cpu.mode = ModeSchedule()
        cpu.pc = Consts.vectorAddress
    }

    @inlinable @inline(__always) static func releaseBusLock(_ cpu: inout i860Xp) {
        let lockHeld: Bool
        if case .none = cpu.lockState { lockHeld = cpu.c[.dirbase] & Consts.dirbaseBL != 0 } else { lockHeld = true }
        guard lockHeld else { return }
        cpu.c[.dirbase] &= ~Consts.dirbaseBL
        cpu.c[.epsr] |= Consts.epsrIL
        cpu.lockState = .none
    }

    /// bri with a trap bit set (240875-001 page 7-18): U and IM come back, the trap bits are
    /// cleared, and DIM and DS give the mode the target starts in.
    @inlinable static func leaveTrap(_ cpu: inout i860Xp) {
        let saved = cpu.c[.psr]
        var psr = saved & ~(Consts.psrTrapBits | Consts.psrU | Consts.psrIM)
        if saved & Consts.psrPU != 0 { psr |= Consts.psrU }
        if saved & Consts.psrPIM != 0 { psr |= Consts.psrIM }
        cpu.c[.psr] = psr
        cpu.mode = ModeSchedule(savedDual: saved & Consts.psrDIM != 0, savedSwitch: saved & Consts.psrDS != 0)
        cpu.completion = .resumed
    }

    @inlinable static func unrecognized(_ cpu: inout i860Xp) {
        raise(&cpu, Consts.psrIT)
    }
}
