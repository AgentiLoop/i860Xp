import Testing
@testable import i860Xp

/// TestBus that fails one bus cycle on request.
struct FaultingBus: i860XpBus {
    var memory = TestBus()
    var pending: i860XpBusFault?
    var interruptRequest = false

    mutating func readByte(at address: UInt32) -> UInt8 { memory.readByte(at: address) }
    mutating func readWord(at address: UInt32) -> UInt16 { memory.readWord(at: address) }
    mutating func longRead(at address: UInt32) -> UInt32 { memory.longRead(at: address) }
    mutating func writeByte(_ value: UInt8, at address: UInt32) { memory.writeByte(value, at: address) }
    mutating func writeWord(_ value: UInt16, at address: UInt32) { memory.writeWord(value, at: address) }
    mutating func writeLong(_ value: UInt32, at address: UInt32) { memory.writeLong(value, at: address) }
    mutating func readBootByte(at address: UInt32) -> UInt8 { memory.readBootByte(at: address) }
    mutating func takeBusFault() -> i860XpBusFault? { defer { pending = nil }; return pending }
}

/// Bus and parity error traps on the N11 (data book 240874-001, §2.2.4, §2.2.10, §2.8.6, §2.8.7, §4.2.5).
@Suite struct BusFaultTests {
    /// An N11 at $1000 with BEF and PEF cleared and bear read, so errors can trap.
    static func armed(_ program: [UInt32]) -> (i860Xp, FaultingBus) {
        var (cpu, bus) = machine(program)
        cpu.reset(interruptPin: false, model: .n11)
        cpu.pc = 0x1000
        for index in 1..<32 { cpu[r: index] = 0 }
        cpu[.epsr] &= ~(Consts.epsrBEF | Consts.epsrPEF)
        cpu.bearRead = true
        return (cpu, FaultingBus(memory: bus))
    }

    static func cycle(_ cpu: inout i860Xp, _ bus: inout FaultingBus, failing fault: i860XpBusFault? = nil) {
        bus.pending = fault
        cpu.cycle(memory: &bus)
    }

    @Test func aBusErrorTrapsAndLatchesBear() {
        var (cpu, bus) = Self.armed([Asm.ldl(0x2000, 0, 3), Asm.nop])
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.bus, at: 0x2004))
        #expect(cpu.pc == Consts.vectorAddress)
        #expect(cpu[.psr] & Consts.psrIN != 0)
        #expect(cpu[.epsr] & Consts.epsrBEF != 0 && cpu[.epsr] & Consts.epsrPEF == 0)
        #expect(cpu[.epsr] & Consts.epsrBS != 0)              // supervisor at the time
        #expect(cpu[.bear] == 0x2000)                          // bits 31..3
    }

    @Test func aParityErrorInUserModeSetsPEFAndClearsBS() {
        var (cpu, bus) = Self.armed([Asm.ldl(0x2000, 0, 3), Asm.nop])
        cpu[.psr] |= Consts.psrU
        cpu[.epsr] |= Consts.epsrBS
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.parity, at: 0x200F))
        #expect(cpu[.epsr] & Consts.epsrPEF != 0 && cpu[.epsr] & Consts.epsrBEF == 0)
        #expect(cpu[.epsr] & Consts.epsrBS == 0 && cpu[.bear] == 0x2008)
        #expect(cpu[.psr] & Consts.psrPU != 0)                // trapped from user mode
    }

    /// IM clear and an open lock sequence do not hold off BERR (§4.2.5).
    @Test func neitherIMNorALockMasksIt() {
        var (cpu, bus) = Self.armed([Asm.rrr(0x13, 0, 0, 0) | 1, Asm.nop, Asm.nop, Asm.nop])   // lock
        Self.cycle(&cpu, &bus)
        #expect(cpu.lockState != .none && cpu[.psr] & Consts.psrIM == 0)
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.bus, at: 0x3000))
        #expect(cpu.pc == Consts.vectorAddress && cpu[.bear] == 0x3000)
    }

    /// Masked by BEF or PEF (set at RESET), and until bear is read after a trap; ld.c bear and
    /// clearing the flag re-arm it.
    @Test func furtherErrorsWaitForTheFlagsAndBear() {
        var (fresh, freshBus) = machine([Asm.nop, Asm.nop])
        fresh.reset(interruptPin: false, model: .n11)
        fresh.pc = 0x1000
        var faulting = FaultingBus(memory: freshBus)
        freshBus = TestBus()
        Self.cycle(&fresh, &faulting, failing: i860XpBusFault(.bus, at: 0x10))
        #expect(fresh.pc == 0x1004)                            // BEF and PEF set at RESET: ignored

        let handler = [Asm.ldc(.bear, 4), Asm.nop]
        var (cpu, bus) = Self.armed([Asm.nop, Asm.nop, Asm.nop, Asm.nop])
        bus.memory.load(handler, at: Consts.vectorAddress)
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.bus, at: 0x2000))
        #expect(cpu.pc == Consts.vectorAddress)
        cpu[.epsr] &= ~Consts.epsrBEF                          // flag cleared, bear not yet read
        cpu.pc = 0x1000
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.parity, at: 0x4000))
        #expect(cpu.pc == 0x1004 && cpu[.bear] == 0x2000)      // still frozen: ignored
        cpu.pc = Consts.vectorAddress
        Self.cycle(&cpu, &bus)                                 // ld.c bear
        #expect(cpu[r: 4] == 0x2000)
        cpu.pc = 0x1000
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.parity, at: 0x4000))
        #expect(cpu.pc == Consts.vectorAddress && cpu[.bear] == 0x4000)

        // bear read but PEF left set: still masked.
        cpu.pc = Consts.vectorAddress
        Self.cycle(&cpu, &bus)
        cpu.pc = 0x1000
        Self.cycle(&cpu, &bus, failing: i860XpBusFault(.bus, at: 0x5000))
        #expect(cpu.pc == 0x1004 && cpu[.bear] == 0x4000 && cpu[.epsr] & Consts.epsrBEF == 0)
    }

    @Test func defaultProcessorConsumesMaskedBusFaults() {
        var (cpu, bus) = machine([Asm.nop, Asm.nop])
        var faulting = FaultingBus(memory: bus)
        bus = TestBus()
        Self.cycle(&cpu, &faulting, failing: i860XpBusFault(.bus, at: 0x10))
        #expect(cpu.pc == 0x1004 && faulting.pending == nil)
        #expect(cpu[.epsr] & (Consts.epsrBEF | Consts.epsrPEF) == Consts.epsrBEF | Consts.epsrPEF)
    }
}
