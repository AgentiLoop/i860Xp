import Testing
@testable import i860Xp

/// i860Xp.snoop, the inquiry cycle a board makes for another bus master (data book 240874-001,
/// §3.3, Table 3.3, HIT# and HITM#).
@Suite struct SnoopTests {
    typealias Cache = DataCacheTests

    @Test func aModifiedLineIsWrittenBackAndShared() {
        var (cpu, bus) = Cache.xp()
        _ = Cache.read(&cpu, &bus, 0x2000)
        Cache.write(&cpu, &bus, 0x1111_2222, 0x201C)
        #expect(cpu.snoop(at: 0x2008, invalidate: false, memory: &bus) == SnoopResult(hit: true, modified: true))
        #expect(bus.memory.longRead(at: 0x201C) == 0x1111_2222)
        #expect(Cache.state(cpu, 0x2000) == .shared)
        #expect(cpu.snoop(at: 0x2000, invalidate: false, memory: &bus) == SnoopResult(hit: true, modified: false))
    }

    @Test func anInvalidatingInquiryLetsTheProcessorSeeAnotherMastersWrite() {
        var (cpu, bus) = Cache.xp()
        bus.memory.writeLong(1, at: 0x3004)
        _ = Cache.read(&cpu, &bus, 0x3004)
        // The other master writes the line: snoop with INV, then the write.
        #expect(cpu.snoop(at: 0x3000, invalidate: true, memory: &bus) == SnoopResult(hit: true, modified: false))
        bus.memory.writeLong(2, at: 0x3004)
        #expect(Cache.state(cpu, 0x3000) == .invalid && Cache.read(&cpu, &bus, 0x3004) == 2)
        #expect(cpu.snoop(at: 0x7000, invalidate: true, memory: &bus) == SnoopResult(hit: false, modified: false))
    }

    @Test func theInstructionCacheIsSnoopedToo() {
        var (cpu, bus) = Cache.xp([Asm.nop, Asm.nop, Asm.nop, Asm.nop])
        #expect(cpu.instruction(at: 0x1010 - 8, memory: &bus) == Asm.nop)
        bus.memory.load([Asm.trap, Asm.trap], at: 0x1008)
        // INV = 0: the line stays (S), still the old words.
        #expect(cpu.snoop(at: 0x1000, invalidate: false, memory: &bus) == SnoopResult(hit: true, modified: false))
        #expect(cpu.instruction(at: 0x1008, memory: &bus) == Asm.nop)
        // INV = 1: gone, so the next fetch reads the new words.
        #expect(cpu.snoop(at: 0x101F, invalidate: true, memory: &bus).hit)
        #expect(cpu.instruction(at: 0x1008, memory: &bus) == Asm.trap)
    }

    /// The instruction cache is looked up by virtual address but snooped by bus address.
    @Test func instructionLinesAreSnoopedByTheirPhysicalAddress() {
        var (cpu, bus) = Cache.xp()
        bus.memory.writeLittleLong(0x0000_00E7, at: 0x10004)   // 4 MB page: virtual 4 MB maps to 0
        cpu[.dirbase] = 0x10000 | 1
        bus.memory.load([Asm.nop, Asm.nop], at: 0x1000)
        #expect(cpu.instruction(at: 0x40_1000, memory: &bus) == Asm.nop)
        bus.memory.load([Asm.trap, Asm.trap], at: 0x1000)
        #expect(!cpu.snoop(at: 0x40_1000, invalidate: true, memory: &bus).hit)   // virtual: no line there
        #expect(cpu.instruction(at: 0x40_1000, memory: &bus) == Asm.nop)
        #expect(cpu.snoop(at: 0x1000, invalidate: true, memory: &bus).hit)
        #expect(cpu.instruction(at: 0x40_1000, memory: &bus) == Asm.trap)
    }

    @Test func defaultProcessorSnoopsInstructions() {
        var (cpu, bus) = machine([Asm.nop, Asm.nop])
        _ = cpu.instruction(at: 0x1000, memory: &bus)
        #expect(cpu.snoop(at: 0x1000, invalidate: true, memory: &bus) == SnoopResult(hit: true, modified: false))
        bus.load([Asm.trap, Asm.trap], at: 0x1000)
        #expect(cpu.instruction(at: 0x1000, memory: &bus) == Asm.trap)
    }

    @Test func copiesSnoopOnlyThemselves() {
        var (cpu, bus) = Cache.xp([Asm.nop, Asm.nop])
        _ = cpu.instruction(at: 0x1000, memory: &bus)
        _ = Cache.read(&cpu, &bus, 0x2000)
        var copy = cpu
        _ = copy.snoop(at: 0x1000, invalidate: true, memory: &bus)
        _ = copy.snoop(at: 0x2000, invalidate: true, memory: &bus)
        #expect(cpu.snoop(at: 0x1000, invalidate: false, memory: &bus).hit)
        #expect(Cache.state(cpu, 0x2000) == .exclusive && Cache.state(copy, 0x2000) == .invalid)
    }
}
