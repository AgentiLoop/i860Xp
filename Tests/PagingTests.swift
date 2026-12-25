import Testing
@testable import i860Xp

/// Page directory at $10000, one page table at $11000. Virtual $00400000–$004FFFFF maps
/// through it; the code page at $1000 is mapped one to one by a second table at $12000.
private func pagedMachine(_ program: [UInt32], user: Bool = false) -> (i860Xp, TestBus) {
    var (cpu, bus) = machine(program)
    bus.writeLittleLong(0x12000 | 0x07, at: 0x10000)          // directory 0: identity table
    bus.writeLittleLong(0x11000 | 0x07, at: 0x10004)          // directory 1
    bus.writeLittleLong(0x01000 | 0x67, at: 0x12004)          // page 1: code, accessed and dirty
    bus.writeLittleLong(0xFF000 | 0x67, at: 0x12000 + 0xFF * 4) // nothing; filler
    bus.writeLittleLong(0x20000 | 0x47, at: 0x11000)          // $400000: present, writable, user, dirty
    bus.writeLittleLong(0x21000 | 0x07, at: 0x11004)          // $401000: clean
    bus.writeLittleLong(0x22000 | 0x45, at: 0x11008)          // $402000: read only
    bus.writeLittleLong(0x23000 | 0x43, at: 0x1100C)          // $403000: supervisor only
    bus.writeLittleLong(0, at: 0x11010)                       // $404000: not present
    cpu[.dirbase] = 0x10000 | 1
    if user { cpu[.psr] |= 0x40 }
    return (cpu, bus)
}

@Test func translationAndAccessedBits() {
    let program = Asm.li(0x0040_0000, 2) + Asm.li(0xCAFE_F00D, 3) + [Asm.stl(3, 0x10, 2), Asm.ldl(0x10, 2, 4), Asm.nop, Asm.nop]
    var (cpu, bus) = pagedMachine(program)
    step(&cpu, &bus, 6)
    #expect(cpu[r: 4] == 0xCAFE_F00D)
    #expect(bus.readLittleLong(at: 0x20010) == 0xCAFE_F00D)
    #expect(bus.readLittleLong(at: 0x10004) & 0x20 != 0) // directory entry accessed
    #expect(bus.readLittleLong(at: 0x11000) & 0x20 != 0) // page accessed
    #expect(cpu[.psr] & 0x1F00 == 0)
}

@Test func writeToACleanPageFaultsUntilItIsDirty() {
    let program = Asm.li(0x0040_1000, 2) + [Asm.ldl(0, 2, 4), Asm.stl(2, 8, 2), Asm.nop, Asm.nop]
    var (cpu, bus) = pagedMachine(program)
    step(&cpu, &bus, 4)
    #expect(cpu.pc == 0xFFFF_FF00) // fetched untranslated? no: the trap address is not mapped either
    #expect(cpu[.fir] == 0x100C && cpu[.psr] & 0x800 != 0) // data access fault at the store
    #expect(bus.readLittleLong(at: 0x21008) == 0)
    // The system sets the dirty bit, flushes the TLB with ITI and runs the store again.
    bus.writeLittleLong(0x21000 | 0x67, at: 0x11004)
    cpu.emptyPageCache()
    cpu.flushFetchCache()
    cpu[.psr] &= ~0x1F00
    cpu.pc = 0x100C
    step(&cpu, &bus, 1)
    #expect(bus.readLittleLong(at: 0x21008) == 0x0040_1000)
}

// Split in three: as one function its debug frame (each #expect copies the processor) came
// within a few KB of the test thread's 512 KB stack once the reset path was added on top.
@Test func missingPages() {
    // Not present: data access fault, the destination register untouched.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_4000, 2) + [Asm.addui(7, 0, 4), Asm.ldl(0, 2, 4), Asm.nop])
    step(&cpu, &bus, 4)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x100C && cpu[r: 4] == 7)
}

@Test func supervisorWritesToReadOnlyPages() {
    // Supervisor: writes a read-only page unless EPSR.WP is set.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_2000, 2) + [Asm.stl(2, 0, 2), Asm.nop])
    step(&cpu, &bus, 3)
    #expect(cpu[.psr] & 0x1F00 == 0 && bus.readLittleLong(at: 0x22000) == 0x0040_2000)
    (cpu, bus) = pagedMachine(Asm.li(0x0040_2000, 2) + [Asm.stl(2, 0, 2), Asm.nop])
    cpu[.epsr] |= 1 << 14
    step(&cpu, &bus, 3)
    #expect(cpu[.psr] & 0x800 != 0 && bus.readLittleLong(at: 0x22000) == 0)
}

@Test func userAccessToProtectedPages() {
    // User: no access to a supervisor page, no write to a read-only one, reads allowed.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_3000, 2) + [Asm.ldl(0, 2, 4), Asm.nop], user: true)
    step(&cpu, &bus, 3)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.psr] & 0x80 != 0) // PU records user mode
    (cpu, bus) = pagedMachine(Asm.li(0x0040_2000, 2) + [Asm.ldl(0, 2, 4), Asm.stl(2, 0, 2), Asm.nop, Asm.nop], user: true)
    step(&cpu, &bus, 4)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x100C)
}

@Test func instructionAccessFault() {
    var (cpu, bus) = pagedMachine([Asm.addui(0x4000, 0, 2), Asm.bri(2), Asm.nop, Asm.nop])
    step(&cpu, &bus, 3)
    #expect(cpu.pc == 0x4000)
    cpu.cycle(memory: &bus) // page 4 of the identity table is not present
    #expect(cpu[.psr] & 0x400 != 0 && cpu[.fir] == 0x4000)
    #expect(cpu.pc == 0xFFFF_FF00)
}

@Test(arguments: [UInt32(0x4000), UInt32(0x4004)])
func failedFetchDoesNotExecuteOrCacheInstructions(address: UInt32) {
    var (cpu, bus) = pagedMachine([Asm.nop, Asm.nop])
    cpu.pc = address
    cpu[r: 8] = 123
    cpu.cycle(memory: &bus)
    #expect(cpu.pc == 0xFFFF_FF00)
    #expect(cpu[.fir] == address)
    #expect(cpu[.psr] & 0x1F00 == 0x400)
    #expect(cpu[r: 8] == 123)
    #expect(cpu.faultAddress == address)

    // Repair the mapping without flushing the instruction cache: a failed fetch
    // must not have installed an instruction pair.
    bus.writeLittleLong(0x24000 | 0x67, at: 0x12010)
    bus.load([Asm.addui(1, 8, 8), Asm.addui(2, 8, 8)], at: 0x24000)
    cpu[.psr] = 0
    cpu.pc = address
    step(&cpu, &bus, address & 4 == 0 ? 2 : 1)
    #expect(cpu[r: 8] == (address & 4 == 0 ? 126 : 125))
    #expect(cpu.pc == 0x4008)
}

/// call links r1 before its delay slot (240875-001 page 7-18), so a slot that cannot be fetched
/// finds it linked; the handler executes the call again.
@Test func failedDelayFetchLeavesTheBranchToBeRetried() {
    var (cpu, bus) = pagedMachine([Asm.nop])
    bus.load([Asm.nop, Asm.call(4)], at: 0x1FF8)
    cpu.pc = 0x1FFC
    cpu[r: 1] = 123
    cpu.cycle(memory: &bus)
    #expect(cpu.pc == 0xFFFF_FF00)
    #expect(cpu[.fir] == 0x2000)
    #expect(cpu[.psr] & 0x1F00 == 0x400)
    #expect(cpu[.psr] & 0x2000 == 0) // DS records a delayed mode switch, not a branch delay slot
    #expect(cpu[r: 1] == 0x2004)
}

@Test func debuggerFetchFailureRestoresTrapState() {
    var (cpu, bus) = pagedMachine([Asm.nop])
    cpu.firUnread = true
    cpu.completion = .trapped
    cpu[.psr] = 0x100
    #expect(cpu.instruction(at: 0x4000, memory: &bus) == nil)
    #expect(cpu.firUnread && cpu.completion == .trapped)
    #expect(cpu[.psr] == 0x100)
}


@Test func pageCacheKeepsATranslationUntilFlushed() {
    let program = Asm.li(0x0040_0000, 2) + [Asm.ldl(0, 2, 4), Asm.nop, Asm.ldl(0, 2, 5), Asm.nop,
        Asm.addui(0x21, 0, 6), Asm.orh(1, 6, 6), Asm.stc(6, .dirbase), Asm.nop, Asm.ldl(0, 2, 7), Asm.nop]
    var (cpu, bus) = pagedMachine(program)
    bus.writeLittleLong(0x1111_1111, at: 0x20000)
    bus.writeLittleLong(0x2222_2222, at: 0x30000)
    step(&cpu, &bus, 4)
    #expect(cpu[r: 4] == 0x1111_1111)
    bus.writeLittleLong(0x30000 | 0x67, at: 0x11000) // the table changes behind the TLB
    step(&cpu, &bus, 2)
    #expect(cpu[r: 5] == 0x1111_1111)
    step(&cpu, &bus, 6) // dirbase with ITI
    #expect(cpu[r: 7] == 0x2222_2222)
    #expect(cpu[.dirbase] == 0x10001)
}

@Test func faultInAShadowAndAutoIncrement() {
    // The store in the delay slot faults: fir holds the slot's address, the branch is
    // not taken, and the handler restarts at the branch.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_4000, 2) + [Asm.br(4), Asm.stl(2, 0, 2), Asm.nop, Asm.nop])
    step(&cpu, &bus, 4)
    #expect(cpu.pc == 0xFFFF_FF00 && cpu[.fir] == 0x100C && cpu[.psr] & 0x800 != 0)
    // A faulting fld with auto-increment has already updated its base register: the
    // trap handler finds the effective address there (NeXT's i860 kernel relies on it)
    // and takes the displacement off again before it runs the instruction a second time.
    (cpu, bus) = pagedMachine(Asm.li(0x0040_3FF8, 2) + [Asm.fld(8, 2, 4, size: 8, increment: true), Asm.nop])
    step(&cpu, &bus, 3)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[r: 2] == 0x0040_4000 && cpu.faultAddress == 0x0040_4000)
    bus.writeLittleLong(0x24000 | 0x67, at: 0x11010)
    bus.writeLong(0x0123_4567, at: 0x24000)
    bus.writeLong(0x89AB_CDEF, at: 0x24004)
    cpu.emptyPageCache()
    cpu[.psr] &= ~0x1F00
    cpu[r: 2] = 0x0040_3FF8
    cpu.pc = 0x1008
    step(&cpu, &bus, 1)
    #expect(cpu[r: 2] == 0x0040_4000 && cpu[f: 4] == 0x89AB_CDEF && cpu[f: 5] == 0x0123_4567)
}

// The page last read and the page last written are remembered, to save the search of
// the TLB. What is remembered is an access in one mode: another mode is checked anew.
@Test func rememberedPageIsCheckedAgainInAnotherMode() {
    // A supervisor reads a supervisor page twice; the same read in user mode faults.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_3000, 2) + [Asm.ldl(0, 2, 4), Asm.ldl(4, 2, 5), Asm.ldl(8, 2, 6), Asm.nop])
    bus.writeLittleLong(0x1234_5678, at: 0x23000)
    bus.writeLittleLong(0x9ABC_DEF0, at: 0x23004)
    step(&cpu, &bus, 4)
    #expect(cpu[r: 4] == 0x1234_5678 && cpu[r: 5] == 0x9ABC_DEF0 && cpu[.psr] & 0x1F00 == 0)
    cpu[.psr] |= 0x40
    step(&cpu, &bus, 1)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x1010)

    // A supervisor writes a read-only page; with EPSR.WP set the next write faults.
    (cpu, bus) = pagedMachine(Asm.li(0x0040_2000, 2) + [Asm.stl(2, 0, 2), Asm.stl(2, 4, 2), Asm.stl(2, 8, 2), Asm.nop])
    step(&cpu, &bus, 4)
    #expect(bus.readLittleLong(at: 0x22004) == 0x0040_2000 && cpu[.psr] & 0x1F00 == 0)
    cpu[.epsr] |= 1 << 14
    step(&cpu, &bus, 1)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x1010 && bus.readLittleLong(at: 0x22008) == 0)
}

@Test func rememberedPageServesOnlyItsKindOfAccess() {
    // Read, then written: the read of a clean page does not let the write through.
    var (cpu, bus) = pagedMachine(Asm.li(0x0040_1000, 2) + [Asm.ldl(0, 2, 4), Asm.ldl(4, 2, 5), Asm.stl(2, 8, 2), Asm.nop])
    step(&cpu, &bus, 5)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x1010 && bus.readLittleLong(at: 0x21008) == 0)
    // Two pages in turn, read and written: each access reaches its own page.
    let program = Asm.li(0x0040_0000, 2) + Asm.li(0x0040_2000, 3) + [
        Asm.ldl(0, 3, 4), Asm.stl(4, 0, 2), Asm.ldl(4, 3, 5), Asm.stl(5, 4, 2), Asm.ldl(0, 2, 6), Asm.ldl(4, 2, 7), Asm.nop, Asm.nop,
    ]
    (cpu, bus) = pagedMachine(program)
    bus.writeLittleLong(0x0BAD_CAFE, at: 0x22000)
    bus.writeLittleLong(0x0DEC_ADE5, at: 0x22004)
    step(&cpu, &bus, program.count)
    #expect(cpu[r: 6] == 0x0BAD_CAFE && cpu[r: 7] == 0x0DEC_ADE5 && cpu[.psr] & 0x1F00 == 0)
    #expect(bus.readLittleLong(at: 0x20000) == 0x0BAD_CAFE && bus.readLittleLong(at: 0x20004) == 0x0DEC_ADE5)
    // The page table changes and the TLB is flushed: the page remembered goes with it.
    cpu.pc = 0x1010
    bus.writeLittleLong(0x21000 | 0x67, at: 0x11008) // $402000 is now where $401000 was
    bus.writeLittleLong(0x5555_AAAA, at: 0x21000)
    cpu.emptyPageCache()
    step(&cpu, &bus, 1)
    #expect(cpu[r: 4] == 0x5555_AAAA)
}
