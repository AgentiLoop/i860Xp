import Testing
@testable import i860Xp

/// The interlocked sequence of section 5.14, and the watchdog of section 7.3.
///
/// "lock — set BL in dirbase … external interrupts are disabled from the first
/// instruction after the lock until the location is unlocked." "unlock — clear BL in
/// dirbase. The next load or store unlocks the location (regardless of whether it hits
/// in the cache). Interrupts are enabled."
@Suite struct InterlockTests {
    static let lock: UInt32 = 0x13 << 26 | 1
    static let unlock: UInt32 = 0x13 << 26 | 7
    static let BL: UInt32 = 1 << 4
    static let IL: UInt32 = 1 << 13
    static let IT: UInt32 = 1 << 8

    /// lock sets BL; unlock clears it; the sequence itself ends one load later.
    @Test func lockAndUnlockMoveTheBit() {
        var (cpu, bus) = machine([Self.lock, Asm.nop, Self.unlock, Asm.nop,
                                  Asm.ldl(0x40, 0, 3), Asm.nop, Asm.nop, Asm.nop])
        step(&cpu, &bus, 2)
        #expect(cpu[.dirbase] & Self.BL != 0, "lock sets BL")
        #expect(cpu.interlocked)
        step(&cpu, &bus, 2)
        #expect(cpu[.dirbase] & Self.BL == 0, "unlock clears it")
        #expect(cpu.interlocked, "but the sequence runs until the next load or store")
        step(&cpu, &bus, 2)
        #expect(!cpu.interlocked, "which this load is")
    }

    /// "If the processor encounters another lock instruction before unlocking the bus
    /// or an unlock with no preceeding lock, that instruction is ignored."
    @Test func theSecondLockAndTheStrayUnlockAreIgnored() {
        var (cpu, bus) = machine([Self.unlock, Asm.nop, Asm.nop, Asm.nop])
        step(&cpu, &bus, 2)
        #expect(!cpu.interlocked && cpu[.dirbase] & Self.BL == 0, "an unlock alone does nothing")

        (cpu, bus) = machine([Self.lock, Asm.nop, Asm.nop, Asm.nop, Self.lock, Asm.nop,
                              Asm.nop, Asm.nop])
        step(&cpu, &bus, 2)
        let began = cpu.lockedAt
        step(&cpu, &bus, 4)
        #expect(cpu.lockedAt == began, "the second lock did not restart the count")
    }

    /// "External interrupts are disabled from the first instruction after the lock
    /// until the location is unlocked."
    @Test func interruptsAreHeldOffForTheSequence() {
        var (cpu, bus) = machine([Self.lock, Asm.nop, Asm.nop, Asm.nop,
                                  Self.unlock, Asm.nop, Asm.ldl(0x40, 0, 3), Asm.nop,
                                  Asm.nop, Asm.nop])
        cpu[.psr] = 1 << 4                      // IM
        bus.interruptRequest = true
        step(&cpu, &bus, 2)
        #expect(cpu.pc != 0xFFFF_FF00, "the interrupt waits")
        step(&cpu, &bus, 2)
        #expect(cpu.pc != 0xFFFF_FF00, "still waiting")
        step(&cpu, &bus, 3)
        #expect(cpu.pc == 0xFFFF_FF00, "and arrives once the sequence is over")
    }

    /// "If, following a lock instruction, the processor does not encounter a load or
    /// store following an unlock instruction by the time it has executed 30-33
    /// instructions, it triggers an instruction fault … the trap handler will find
    /// both IL and IT set."
    @Test func theWatchdogFaultsASequenceThatNeverEnds() {
        var program: [UInt32] = [Self.lock, Asm.nop]
        for _ in 0..<40 { program.append(Asm.nop) }
        var (cpu, bus) = machine(program)
        // Cycle by cycle, since the trap must be caught where it happens: running on
        // would carry the processor into the handler.
        var cycles = 0
        while cpu.pc != 0xFFFF_FF00 && cycles < 60 {
            cpu.cycle(memory: &bus)
            cycles += 1
            if cycles == 20 {
                #expect(cpu.pc != 0xFFFF_FF00, "a sequence inside the limit is left alone")
            }
        }
        #expect(cpu.executed == cpu.lockedAt + Consts.lockStepLimit, "33 instructions after the lock")
        #expect(cpu[.psr] & Self.IT != 0, "IT")
        #expect(cpu[.epsr] & Self.IL != 0, "and IL, so the handler knows what it was")
        #expect(!cpu.interlocked, "and the sequence is over")
    }

    /// "If a trap occurs after a lock instruction but before the load or store that
    /// follows the corresponding unlock, the processor clears BL and sets the IL
    /// (interlock) bit of epsr."
    @Test func aTrapInTheSequenceGivesUpTheLock() {
        var (cpu, bus) = machine([Self.lock, Asm.nop, Asm.trap, Asm.nop, Asm.nop, Asm.nop])
        step(&cpu, &bus, 2)
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[.dirbase] & Self.BL == 0, "BL is given up")
        #expect(cpu[.epsr] & Self.IL != 0, "and IL says why")
        #expect(!cpu.interlocked)
    }
}

