import Testing
@testable import i860Xp

/// TestBus plus a record of the N11's I/O, interrupt-acknowledge and special cycles.
private struct IOBus: i860XpBus {
    var memory = TestBus()
    var ports: [UInt32: UInt32] = [:]
    var log: [String] = []
    var vector: UInt32 = 0

    mutating func readByte(at address: UInt32) -> UInt8 { memory.readByte(at: address) }
    mutating func readWord(at address: UInt32) -> UInt16 { memory.readWord(at: address) }
    mutating func longRead(at address: UInt32) -> UInt32 { memory.longRead(at: address) }
    mutating func writeByte(_ value: UInt8, at address: UInt32) { memory.writeByte(value, at: address) }
    mutating func writeWord(_ value: UInt16, at address: UInt32) { memory.writeWord(value, at: address) }
    mutating func writeLong(_ value: UInt32, at address: UInt32) { memory.writeLong(value, at: address) }
    mutating func readBootByte(at address: UInt32) -> UInt8 { memory.readBootByte(at: address) }

    mutating func readIO(at address: UInt32, size: Int) -> UInt32 { log.append("in \(address) \(size)"); return ports[address] ?? 0 }
    mutating func writeIO(_ value: UInt32, at address: UInt32, size: Int) { log.append("out \(address) \(size)"); ports[address] = value }
    mutating func interruptAcknowledge(at address: UInt32, size: Int) -> UInt32 { log.append("inta \(address) \(size)"); return vector }
    mutating func specialCycle(at address: UInt32, size: Int) { log.append("scyc \(address) \(size)") }
}

/// An N11 out of reset and out of CS8 mode, with `program` at $1000.
private func n11Machine(_ program: [UInt32], bigEndian: Bool = false) -> (i860Xp, IOBus) {
    var (cpu, bus) = machine(program, bigEndian: bigEndian)
    let epsr = cpu[.epsr] & 0x0080_0000
    cpu.reset(model: .n11)
    cpu[.dirbase] = 0
    cpu[.epsr] |= epsr
    cpu.pc = 0x1000
    return (cpu, IOBus(memory: bus))
}

private func step(_ cpu: inout i860Xp, _ bus: inout IOBus, _ count: Int) {
    let end = cpu.executed + UInt64(count)
    while cpu.executed < end { cpu.cycle(memory: &bus) }
}

/// Core escape: src2, dest, src1, size code (0 b, 1 s, 2 l) and the escape number.
private func escape(_ code: UInt32, src1: Int = 0, src2: Int, dest: Int = 0, size: UInt32 = 2) -> UInt32 {
    Asm.rrr(0x13, src1, src2, dest) | size << 9 | code
}

@Test func legacyModelSelectionAlwaysResetsToXP() {
    var legacy = i860Xp(model: .n10), xp = i860Xp(model: .n11)
    legacy.reset()
    xp.reset()
    #expect(i860XpModel.n10 == .n11)
    #expect(legacy.model == .n11 && legacy[.epsr] == 0x0009_8002)
    #expect(legacy.hasSameState(as: xp))
    legacy.reset(model: .n10)
    #expect(legacy.model == .n11 && legacy.hasSameState(as: xp))
    #expect(xp[.epsr] >> 18 & 0xF == 2)
    #expect(xp[.epsr] & 0x0001_8000 == 0x0001_8000)
}

@Test func n11ControlRegistersAndTheirProtection() {
    let program = Asm.li(0x1234_5678, 2) + [
        Asm.stc(2, .p0), Asm.stc(2, .ccr), Asm.stc(2, .bear),
        Asm.ldc(.p0, 3), Asm.ldc(.ccr, 4), Asm.ldc(.bear, 5), Asm.nop,
    ]
    var (cpu, bus) = n11Machine(program)
    step(&cpu, &bus, 8)
    #expect(cpu[r: 3] == 0x1234_5678 && cpu[r: 4] == 0x1234_5678 && cpu[r: 5] == 0) // bear is read-only
    #expect(cpu[.p0] == 0x1234_5678)

    // In user mode p0...p3 and ccr are readable but not writable.
    let user = Asm.li(0xAAAA_5555, 2) + [Asm.stc(2, .p3), Asm.ldc(.p3, 3), Asm.nop]
    var (cpu2, bus2) = n11Machine(user)
    cpu2[.p3] = 7
    cpu2[.psr] |= 0x40
    step(&cpu2, &bus2, 4)
    #expect(cpu2[.p3] == 7 && cpu2[r: 3] == 7)

    // The default constructor exposes XP registers too.
    var (defaultCPU, defaultBus) = machine([Asm.ldc(.bear, 3), Asm.nop])
    defaultCPU[.bear] = 0x1234_5678
    step(&defaultCPU, &defaultBus, 1)
    #expect(defaultCPU[r: 3] == 0x1234_5678)
}

@Test func n11EPSRKeepsSOReadOnly() {
    let program = Asm.li(0xFFFF_FFFF, 2) + [Asm.stc(2, .epsr), Asm.nop]
    var (cpu, bus) = n11Machine(program)
    let before = cpu[.epsr]
    step(&cpu, &bus, 3)
    #expect(cpu[.epsr] & 0x4000_0000 == 0)                        // SO unchanged
    #expect(cpu[.epsr] & 0x003E_1FFF == before & 0x003E_1FFF)    // type, stepping, DCS, INT
    #expect(cpu[.epsr] & 0x1000_0000 != 0)                        // PT is software's
}

@Test func ioInterruptAcknowledgeAndSpecialCycles() {
    let program = Asm.li(0x80, 2) + Asm.li(0xCAFE_F00D, 3) + [
        escape(9, src1: 3, src2: 2),            // stio.l r3,r2
        escape(8, src2: 2, dest: 4),            // ldio.l r2,r4
        escape(10, src2: 2, dest: 5, size: 0),  // ldint.b r2,r5
        escape(11, src2: 2, size: 0),           // scyc.b r2
        Asm.nop,
    ]
    var (cpu, bus) = n11Machine(program, bigEndian: true)
    bus.vector = 0x42
    step(&cpu, &bus, 8)
    #expect(cpu[r: 4] == 0xCAFE_F00D && cpu[r: 5] == 0x42)
    #expect(bus.log == ["out 128 4", "in 128 4", "inta 128 1", "scyc 128 1"])
    #expect(cpu[.psr] & 0x1F00 == 0)

    // Little-endian mode complements the low address bits, as for data.
    var (le, leBus) = n11Machine(Asm.li(0x80, 2) + [escape(8, src2: 2, dest: 4, size: 1), Asm.nop])
    step(&le, &leBus, 3)
    #expect(leBus.log == ["in 134 2"])

    // Privileged: nothing happens in user mode.
    var (user, userBus) = n11Machine(Asm.li(0x80, 2) + [escape(8, src2: 2, dest: 4), Asm.nop])
    userBus.ports[0x80 ^ 4] = 5
    user[.psr] |= 0x40
    step(&user, &userBus, 3)
    #expect(userBus.log.isEmpty && user[r: 4] == 0)
}

@Test func defaultProcessorSupportsIOEscapes() {
    var (cpu, bus) = machine(Asm.li(0x80, 2) + [escape(8, src2: 2, dest: 4), Asm.nop])
    step(&cpu, &bus, 4)
    #expect(cpu.model == .n11 && cpu[.psr] & 0x100 == 0 && cpu.pc == 0x1010)
}

@Test func quadPipelinedLoad() {
    // Cycles issue whole aligned pairs, so the nops keep the fourth pfld in a later cycle.
    let pfld = Asm.fld(0, 2, 4, size: 16, piped: true)
    var (cpu, bus) = n11Machine(Asm.li(0x2000, 2) + [pfld, pfld, pfld, Asm.nop, pfld, Asm.nop])
    for k: UInt32 in 0..<4 { bus.writeLong(0x1111_1111 &* (k + 1), at: 0x2000 + (k ^ 1) * 4) }
    step(&cpu, &bus, 6)
    #expect(cpu[f: 4] == 0 && cpu[f: 7] == 0)       // three pflds just fill the pipe
    #expect(cpu[.fsr] & 0x0600_0000 == 0x0600_0000) // LRP1:LRP0 = 11, sixteen bytes
    step(&cpu, &bus, 2)
    #expect((4...7).map { cpu[f: $0] } == [0x1111_1111, 0x2222_2222, 0x3333_3333, 0x4444_4444])
    #expect(cpu[.psr] & 0x1F00 == 0)
}

@Test func pipelineUseTrapAndMarker() {
    let pfadd = Asm.fp(0x30, 2, 3, 4, Asm.piped)
    let fadd = Asm.fp(0x30, 2, 3, 4, 0)

    var (cpu, bus) = n11Machine([fadd, Asm.nop, pfadd, Asm.nop])
    step(&cpu, &bus, 2)
    #expect(cpu[.epsr] & 0x2000_0000 == 0)   // scalar: PI untouched
    step(&cpu, &bus, 2)
    #expect(cpu[.epsr] & 0x2000_0000 != 0)   // pipelined: PI set

    var (trapping, trapBus) = n11Machine([fadd, Asm.nop])
    trapping[.epsr] |= 0x1000_0000           // PT
    trapping[f: 2] = 0x3F80_0000
    step(&trapping, &trapBus, 1)
    #expect(trapping[.psr] & 0x100 != 0 && trapping[.fir] == 0x1000)
    #expect(trapping[.epsr] & 0x2000_0000 != 0 && trapping[f: 4] == 0)
}

@Test func trapMarkersForAutoincrementAndShadow() {
    // fld.d with ++ to a misaligned address: data access fault, AI set, DI clear.
    var (cpu, bus) = n11Machine(Asm.li(0x2004, 2) + [Asm.fld(0, 2, 4, size: 8, increment: true), Asm.nop])
    step(&cpu, &bus, 3)
    #expect(cpu[.psr] & 0x800 != 0)
    #expect(cpu[.epsr] & 0x0C00_0000 == 0x0800_0000)

    // A misaligned load in a delay slot: DI set, AI clear.
    var (slot, slotBus) = n11Machine(Asm.li(0x2002, 2) + [Asm.br(4), Asm.ldl(0, 2, 3), Asm.nop, Asm.nop])
    step(&slot, &slotBus, 4)
    #expect(slot[.psr] & 0x800 != 0)
    #expect(slot[.epsr] & 0x0C00_0000 == 0x0400_0000)
}

@Test func autoincrementMarkerDescribesOnlyItsOwnTrap() {
    // fld.d ++ traps with AI; then a plain misaligned ld.l (an opcode the quiet lane runs
    // without the N11's AI note) traps, and AI must be clear for it.
    let program = Asm.li(0x2004, 2) + Asm.li(0x2002, 3)
        + [Asm.fld(0, 2, 4, size: 8, increment: true), Asm.nop, Asm.ldl(0, 3, 5), Asm.nop]
    var (cpu, bus) = n11Machine(program)
    step(&cpu, &bus, 5)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x1010)
    #expect(cpu[.epsr] & 0x0C00_0000 == 0x0800_0000)
    #expect(!cpu.aiTrapped)

    cpu[.psr] &= ~0x800
    cpu.firUnread = false           // as the handler's ld.c fir leaves it
    cpu.pc = 0x1018
    step(&cpu, &bus, 1)
    #expect(cpu[.psr] & 0x800 != 0 && cpu[.fir] == 0x1018)
    #expect(cpu[.epsr] & 0x0C00_0000 == 0)
}

@Test func fourMegabytePages() {
    let program = Asm.li(0x0041_2340, 2) + Asm.li(0xDEAD_BEEF, 3) + [
        Asm.stl(3, 0, 2), Asm.ldl(0x1000, 2, 4), Asm.nop, Asm.nop,
    ]
    var (cpu, bus) = n11Machine(program)
    bus.memory.writeLittleLong(0x0000_00E7, at: 0x10000)   // DIR 0: 4 MB at 0, P W U A D PS
    bus.memory.writeLittleLong(0x0000_00C7, at: 0x10004)   // DIR 1: 4 MB at 0, A clear
    bus.memory.writeLittleLong(0x0002_2222, at: 0x13340)
    cpu[.dirbase] = 0x10000 | 1
    step(&cpu, &bus, 7)
    #expect(cpu[.psr] & 0x1F00 == 0)
    #expect(bus.memory.readLittleLong(at: 0x12340) == 0xDEAD_BEEF)
    #expect(cpu[r: 4] == 0x0002_2222)
    #expect(bus.memory.readLittleLong(at: 0x10004) & 0x20 != 0)  // directory entry accessed

    // A clean 4 MB page faults on a write; its D bit is the directory entry's.
    var (clean, cleanBus) = n11Machine(Asm.li(0x0040_0000, 2) + [Asm.stl(2, 0, 2), Asm.nop])
    cleanBus.memory.writeLittleLong(0x0000_00E7, at: 0x10000)
    cleanBus.memory.writeLittleLong(0x0000_00A7, at: 0x10004)
    clean[.dirbase] = 0x10000 | 1
    step(&clean, &cleanBus, 3)
    #expect(clean[.psr] & 0x800 != 0 && clean[.fir] == 0x1008)
}

@Test func dirbaseKeepsDPSAndLatchesLB() {
    // st.c dirbase with DPS 5 and LB, read it, then store zero and read again: DPS follows, LB stays.
    let program = Asm.li(0x4A, 2) + [Asm.stc(2, .dirbase), Asm.ldc(.dirbase, 3), Asm.stc(0, .dirbase), Asm.ldc(.dirbase, 4)]
    var (cpu, bus) = n11Machine(program)
    step(&cpu, &bus, 6)
    #expect(cpu[r: 3] == 0x4A)
    #expect(cpu[r: 4] == 0x40)
    cpu.reset(model: .n11)
    #expect(cpu[.dirbase] & 0x40 == 0)

    // The default constructor latches LB identically.
    var (defaultCPU, defaultBus) = machine(program)
    step(&defaultCPU, &defaultBus, 6)
    #expect(defaultCPU[r: 3] == 0x4A && defaultCPU[r: 4] == 0x40)
}
