import Testing
@testable import i860Xp

@Test func resetState() {
    var cpu = i860Xp()
    #expect(cpu.stopped)
    cpu.reset()
    #expect(!cpu.stopped)
    #expect(cpu.pc == 0xFFFF_FF00)
    #expect((0..<32).allSatisfy { cpu[r: $0] == 0 }) // implementation policy for undefined registers
    #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0)
    #expect(cpu[.psr] == 0)
    #expect(cpu[.epsr] == 0x0009_8002) // XP reset identity
    #expect(cpu[.dirbase] == 0x80) // CS8 mode
    #expect(!cpu.bigEndian)
}

@Test func bootModeFetchesBytesFromTheROM() {
    var cpu = i860Xp()
    cpu.reset()
    var bus = TestBus()
    // At $FFFFFF00: or 0x1234,r0,r5 ; nop — one ROM byte per address, least significant first.
    for (index, word) in [Asm.ori(0x1234, 0, 5), Asm.nop].enumerated() {
        for byte in 0..<4 { bus.boot[index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    step(&cpu, &bus, 2)
    #expect(cpu[r: 5] == 0x1234)
    #expect(cpu.pc == 0xFFFF_FF08)
    #expect(cpu.executed == 2)
}

@Test func integerArithmeticAndFlags() {
    let program = Asm.li(0xFFFF_FFFF, 2) + Asm.li(0x7FFF_FFFF, 3) + [
        Asm.addui(1, 2, 4),      // $FFFFFFFF + 1: carry
        Asm.ldc(.psr, 10), Asm.ldc(.epsr, 11),
        Asm.addsi(1, 3, 5),      // $7FFFFFFF + 1: signed overflow, src2 >= -src1
        Asm.ldc(.psr, 12), Asm.ldc(.epsr, 13),
        Asm.subu(0, 2, 6),       // 0 - $FFFFFFFF: borrow
        Asm.ldc(.psr, 14), Asm.ldc(.epsr, 15),
        Asm.subsi(5, 3, 7),      // 5 - $7FFFFFFF: src2 > src1
        Asm.ldc(.psr, 16), Asm.ldc(.epsr, 17),
        Asm.addsi(-1, 0, 8),     // -1 + 0: src2 < 1
        Asm.ldc(.psr, 18),
    ]
    var (cpu, bus) = machine(program)
    step(&cpu, &bus, program.count)
    #expect(cpu[r: 4] == 0)
    #expect(cpu[r: 10] & 4 != 0 && cpu[r: 11] & 0x0100_0000 != 0)
    #expect(cpu[r: 5] == 0x8000_0000)
    #expect(cpu[r: 12] & 4 == 0 && cpu[r: 13] & 0x0100_0000 != 0)
    #expect(cpu[r: 6] == 1)
    #expect(cpu[r: 14] & 4 == 0 && cpu[r: 15] & 0x0100_0000 != 0)
    #expect(cpu[r: 7] == 0x8000_0006)
    #expect(cpu[r: 16] & 4 != 0 && cpu[r: 17] & 0x0100_0000 == 0)
    #expect(cpu[r: 8] == 0xFFFF_FFFF)
    #expect(cpu[r: 18] & 4 != 0)
}

@Test func logicAndShifts() {
    let program = Asm.li(0xF0F0_1234, 2) + [
        Asm.imm(0x31, 0xFF00, 2, 3),   // and
        Asm.imm(0x33, 0xFF00, 2, 4),   // andh
        Asm.imm(0x35, 0x00FF, 2, 5),   // andnot
        Asm.imm(0x37, 0xF000, 2, 6),   // andnoth
        Asm.imm(0x3D, 0xFFFF, 2, 7),   // xor
        Asm.imm(0x3F, 0xFFFF, 2, 8),   // xorh
        Asm.rrr(0x3C, 2, 2, 9),        // xor r2,r2: zero sets CC
        Asm.ldc(.psr, 20),
        Asm.imm(0x29, 4, 2, 10),       // shl
        Asm.imm(0x2B, 8, 2, 11),       // shr, shift count 8
        Asm.imm(0x2F, 8, 2, 12),       // shra
        Asm.rrr(0x2C, 2, 0, 13),       // shrd r2,r0: r2:0 >> 8
        Asm.rrr(0x38, 2, 0, 0),        // or into r0 is discarded
    ]
    var (cpu, bus) = machine(program)
    step(&cpu, &bus, program.count)
    #expect(cpu[r: 3] == 0x1200 && cpu[r: 4] == 0xF000_0000 && cpu[r: 5] == 0xF0F0_1200)
    #expect(cpu[r: 6] == 0x00F0_1234 && cpu[r: 7] == 0xF0F0_EDCB && cpu[r: 8] == 0x0F0F_1234)
    #expect(cpu[r: 9] == 0 && cpu[r: 20] & 4 != 0)
    #expect(cpu[r: 10] == 0x0F01_2340 && cpu[r: 11] == 0x00F0_F012 && cpu[r: 12] == 0xFFF0_F012)
    #expect(cpu[r: 13] == 0x3400_0000)
    #expect(cpu[r: 0] == 0)
}

// The byte lanes of both byte orders.
@Test func byteOrders() {
    var cpu = i860Xp()
    cpu.reset()
    var bus = TestBus()
    for (index, character) in "ABCDEFGH".utf8.enumerated() { DataPort.write8(&cpu, character, 0x100 + UInt32(index), memory: &bus) }
    #expect(cpu.read16(0x100, memory: &bus) == 0x4241 && cpu.read16(0x106, memory: &bus) == 0x4847)
    #expect(cpu.read32(0x100, memory: &bus) == 0x4443_4241 && cpu.read32(0x104, memory: &bus) == 0x4847_4645)
    #expect(Array(bus.ram[0x100..<0x108]) == Array("HGFEDCBA".utf8)) // as the board's host sees it
    cpu[.epsr] |= 0x0080_0000
    #expect(cpu.bigEndian)
    #expect(cpu.read8(0x100, memory: &bus) == 0x48 && cpu.read8(0x107, memory: &bus) == 0x41)
    #expect(cpu.read16(0x100, memory: &bus) == 0x4847 && cpu.read32(0x104, memory: &bus) == 0x4443_4241)
}

@Test(arguments: [false, true]) func loadsAndStores(bigEndian: Bool) {
    let program = Asm.li(0x8765_4321, 2) + Asm.li(0x2000, 3) + [
        Asm.stl(2, 0, 3), Asm.sts(2, 4, 3), Asm.stb(2, 6, 3),
        Asm.ldl(0, 3, 4), Asm.lds(4, 3, 5), Asm.ldb(6, 3, 6),
        Asm.lds(0, 3, 7), Asm.ldb(0, 3, 8),
        Asm.rrr(0x04, 3, 0, 9) | 1,    // ld.l r3(r0),r9
        Asm.stl(2, -4, 3), Asm.ldl(-4, 3, 10),
    ]
    var (cpu, bus) = machine(program, bigEndian: bigEndian)
    step(&cpu, &bus, program.count)
    #expect(cpu[r: 4] == 0x8765_4321)
    #expect(cpu[r: 5] == 0x0000_4321 && cpu[r: 6] == 0x0000_0021)
    // Narrow loads sign-extend; which bytes of the long they see depends on the order.
    #expect(cpu[r: 7] == (bigEndian ? 0xFFFF_8765 : 0x0000_4321))
    #expect(cpu[r: 8] == (bigEndian ? 0xFFFF_FF87 : 0x0000_0021))
    #expect(cpu[r: 9] == 0x8765_4321 && cpu[r: 10] == 0x8765_4321)
    #expect(bus.longRead(at: bigEndian ? 0x2000 : 0x2004) == 0x8765_4321)
}

@Test func branchesAndShadows() {
    let program: [UInt32] = [
        Asm.br(2),                // $1000 → $100C, delay slot at $1004
        Asm.addui(1, 0, 2),       // delay slot
        Asm.addui(1, 0, 3),       // skipped
        Asm.call(2),              // $100C → $1018, r1 = $1014
        Asm.addui(2, 0, 4),       // delay slot
        Asm.addui(1, 0, 5),       // skipped
        Asm.addui(7, 0, 6),       // $1018
        Asm.bte(0, 6, 5),         // not taken: r6 != 0
        Asm.btne(0, 6, 1),        // taken → $1028, no delay slot
        Asm.addui(1, 0, 7),       // skipped
        Asm.rrr(0x3C, 0, 0, 8),   // $1028 xor r0,r0,r8: CC set
        Asm.bnct(4),              // not taken: skips its delay slot too
        Asm.addui(1, 0, 9),       // skipped
        Asm.bct(2),               // $1034 taken → $1040
        Asm.imm(0x29, 2, 6, 10),  // delay slot: shl, which leaves CC alone
        Asm.addui(1, 0, 11),      // skipped
        Asm.bnc(1),               // $1040 not taken
        Asm.bc(1),                // taken → $104C
        Asm.addui(1, 0, 12),      // skipped
        Asm.addui(0x1060, 0, 13), // $104C
        Asm.calli(13),            // → $1060, r1 = $1058
        Asm.addui(4, 0, 14),      // delay slot
        Asm.nop, Asm.nop,
        Asm.bri(1),               // $1060 → $1058
        Asm.addui(5, 0, 15),      // delay slot
    ]
    var (cpu, bus) = machine(program)
    step(&cpu, &bus, 18)
    #expect(cpu.pc == 0x1058)
    #expect(cpu[r: 2] == 1 && cpu[r: 3] == 0 && cpu[r: 4] == 2 && cpu[r: 5] == 0 && cpu[r: 6] == 7)
    #expect(cpu[r: 7] == 0 && cpu[r: 9] == 0 && cpu[r: 10] == 28 && cpu[r: 11] == 0 && cpu[r: 12] == 0)
    #expect(cpu[r: 14] == 4 && cpu[r: 15] == 5 && cpu[r: 1] == 0x1058)
}

@Test func loopWithBla() {
    // r4 counts down from 3 by r5 = -1; the loop body adds 10 to r6 in the delay slot.
    let program: [UInt32] = [
        Asm.addsi(-1, 0, 5), Asm.addsi(3, 0, 4),
        Asm.bla(5, 4, 1),         // $1008: sets LCC, falls through the first time (LCC clear)
        Asm.nop,
        Asm.bla(5, 4, -1),        // $1010: loops to itself while LCC
        Asm.addui(10, 6, 6),
        Asm.nop,
    ]
    var (cpu, bus) = machine(program)
    step(&cpu, &bus, 40)
    #expect(cpu[r: 6] == 40) // counter 2, 1, 0, -1: three taken and the fall through
    #expect(cpu[r: 4] == 0xFFFF_FFFE)
    #expect(cpu.pc > 0x1014)
}

/// OF in the epsr, bit 24, which the add and subtract instructions write.
private let overflowFlag: UInt32 = 1 << 24

@Test func controlRegisters() {
    let program = [Asm.ldc(.fir, 2), Asm.ldc(.fir, 3)] + Asm.li(0xFFFF_FFFF, 4) + [
        Asm.stc(4, .fsr), Asm.ldc(.fsr, 5),
        Asm.stc(4, .epsr), Asm.ldc(.epsr, 6),
        Asm.stc(4, .fir), Asm.ldc(.fir, 7),
        Asm.stc(4, .db), Asm.ldc(.db, 8),
        Asm.addui(0x5020, 0, 9), Asm.stc(9, .dirbase), Asm.ldc(.dirbase, 10),
        Asm.addui(0x40, 0, 11), Asm.stc(11, .psr),     // user mode
        Asm.stc(4, .psr), Asm.ldc(.psr, 12),
        Asm.stc(0, .epsr), Asm.ldc(.epsr, 13),
    ]
    var (cpu, bus) = machine(program)
    cpu[.fsr] = 0
    step(&cpu, &bus, program.count)
    #expect(cpu[r: 2] == 0x1000 && cpu[r: 3] == 0x1004) // not after a trap: its own address
    #expect(cpu[r: 5] == 0x003E_01EF)
    #expect(cpu[r: 6] == 0xBFC9_E002) // type, stepping, DCS and INT stay
    #expect(cpu[r: 7] == 0x1024) // fir cannot be written
    #expect(cpu[r: 8] == 0xFFFF_FFFF)
    #expect(cpu[r: 10] == 0x5000 && cpu[r: 9] == 0x5020) // ITI reads zero; the source keeps it
    #expect(cpu[r: 12] == 0xFFFF_000C | 0x40) // user mode changes only CC, LCC and the upper half
    // Table 5-1 marks the epsr write-protected in user mode, and section 5.12 says
    // such a store "is ignored": the register keeps what supervisor mode left in it.
    // Everything but OF, which the adds in between legitimately wrote.
    #expect(cpu[r: 13] & ~overflowFlag == cpu[r: 6] & ~overflowFlag)
    #expect(cpu.bigEndian)
}

@Test func trapAndReturn() {
    // The handler at the trap address reads fir, adds 4 and returns with bri.
    var (cpu, bus) = machine([Asm.addui(0x50, 0, 2), Asm.stc(2, .psr), Asm.trap, Asm.addui(9, 0, 3), Asm.nop, Asm.nop])
    bus.load([Asm.ldc(.fir, 4), Asm.ldc(.psr, 5), Asm.addui(4, 4, 4), Asm.bri(4), Asm.ldc(.fir, 6), Asm.nop], at: 0xFFFF_FF00)
    step(&cpu, &bus, 3)
    #expect(cpu.pc == 0xFFFF_FF00)
    #expect(cpu[.fir] == 0x1008)
    // IT set; U and IM moved to PU and PIM and cleared.
    #expect(cpu[.psr] & 0x1FF0 == 0x01A0)
    step(&cpu, &bus, 5)
    #expect(cpu[r: 4] == 0x100C && cpu[r: 5] & 0x1FF0 == 0x01A0)
    #expect(cpu[r: 6] == 0xFFFF_FF10) // a second ld.c fir reads its own address
    #expect(cpu.pc == 0x100C)
    #expect(cpu[.psr] & 0x1FF0 == 0x00F0) // trap bits cleared, U and IM back
    step(&cpu, &bus, 1)
    #expect(cpu[r: 3] == 9)
}

@Test func unrecognizedAndOverflowTraps() {
    var (cpu, bus) = machine([0x18 << 26 | 0x6, Asm.nop]) // opcode $06 is not an instruction
    cpu.pc = 0x1000
    bus.load([0x06 << 26, Asm.nop], at: 0x1000)
    step(&cpu, &bus, 1)
    #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & 0x100 != 0 && cpu[.fir] == 0x1000)

    let program = Asm.li(0x7FFF_FFFF, 2) + [Asm.addsi(0, 2, 3), Asm.intovr, Asm.addsi(1, 2, 3), Asm.intovr, Asm.nop, Asm.nop]
    (cpu, bus) = machine(program)
    step(&cpu, &bus, 4)
    #expect(cpu.pc == 0x1010) // no overflow: intovr does nothing
    step(&cpu, &bus, 2)
    #expect(cpu.pc == 0xFFFF_FF00 && cpu[.fir] == 0x1014)
    // lock and unlock do nothing.
    (cpu, bus) = machine([0x13 << 26 | 1, 0x13 << 26 | 7, Asm.nop, Asm.nop])
    step(&cpu, &bus, 2)
    #expect(cpu.pc == 0x1008 && cpu[.psr] & 0x1F00 == 0)
}

@Test func externalInterrupt() {
    var (cpu, bus) = machine([Asm.addui(0x10, 0, 2), Asm.stc(2, .psr), Asm.addui(1, 3, 3), Asm.addui(1, 3, 3), Asm.nop, Asm.nop])
    bus.interruptRequest = true
    step(&cpu, &bus, 2) // the second instruction sets IM
    #expect(cpu.pc == 0xFFFF_FF00)
    #expect(cpu[.fir] == 0x1008 && cpu[r: 3] == 0)
    #expect(cpu[.psr] & 0x3F0 == 0x220) // IN, PIM; IM off
    #expect(cpu[.epsr] & 0x0002_0000 != 0)
    // With interrupts masked the pin is only recorded.
    (cpu, bus) = machine([Asm.nop, Asm.nop, Asm.nop, Asm.nop])
    bus.interruptRequest = true
    step(&cpu, &bus, 2)
    #expect(cpu.pc == 0x1008 && cpu[.epsr] & 0x0002_0000 != 0)
    bus.interruptRequest = false
    cpu.cycle(memory: &bus)
    #expect(cpu[.epsr] & 0x0002_0000 == 0)
}

@Test func runCountsInstructionsAndStopsForTheBus() {
    var (cpu, bus) = machine([UInt32](repeating: Asm.nop, count: 64))
    #expect(cpu.run(memory: &bus, instructions: 7) == 8) // the last cached pair completes
    #expect(cpu.pc == 0x1020)
    bus.needsAttention = true
    #expect(cpu.run(memory: &bus, instructions: 100) == 1)
    cpu.stopped = true
    #expect(cpu.run(memory: &bus, instructions: 100) == 0)
}

@Test func tablesAreAddressedInPlace() {
    var words = Bank<X4<X8<UInt32>>, UInt32>(X4(repeating: X8(repeating: 7)))
    #expect(Bank<X4<X8<UInt32>>, UInt32>.indexMask == 31)
    #expect((0..<32).allSatisfy { words[$0] == 7 })
    for index in 0..<32 { words[index] = UInt32(index * 3) }
    #expect((0..<32).allSatisfy { words[$0] == UInt32($0 * 3) && words.peek($0) == UInt32($0 * 3) })
    // An index is taken modulo the size.
    #expect(words[33] == 3 && words[-1] == 93)
    var copy = words
    #expect(copy.sameBits(as: words))
    copy[31] = 0
    #expect(!copy.sameBits(as: words) && words[31] == 93)
    // The XP's instruction cache: 128 sets of four 32-byte lines.
    var cache = WideFetchCache()
    #expect((0..<512).allSatisfy { cache.storage.tags[$0] == 0 })
    let empty = FetchedPair(pair: 0, address: 0)
    cache.insert((empty, empty, empty, FetchedPair(pair: 0x1122_3344_5566_7788, address: 0x0FF8)), address: 0x0FF8, physical: 0x1FF8)
    cache.insert((FetchedPair(pair: 1, address: 0), empty, empty, empty), address: 0, physical: 0)
    #expect(cache.lookup(0x0FF8)?.pair == 0x1122_3344_5566_7788)
    #expect(cache.lookup(0)?.pair == 1 && cache.lookup(32) == nil)
    #expect(cache.storage.physical[WideFetchCache.firstLine(for: 0x0FF8)] == 0x1FE0)
    var controls = ControlFile()
    for index in 0..<16 { controls[index] = UInt32(index + 1) }
    #expect(controls[0] == 1 && controls[5] == 6 && controls[11] == 12)
    #expect((0..<12).allSatisfy { controls[$0] == UInt32($0 + 1) } && (12..<16).allSatisfy { controls[$0] == 0 })
}

@Test func sameStateIgnoresTheCaches() {
    let program = Asm.li(0x1234_5678, 2) + [Asm.br(-1), Asm.nop]
    var (cpu, bus) = machine(program)
    step(&cpu, &bus, 4)
    let before = cpu
    // Once round the loop: back in the same state, whatever the caches now hold.
    step(&cpu, &bus, 2)
    #expect(cpu.hasSameState(as: before) && cpu.executed != before.executed)
    cpu.flushFetchCache()
    cpu.emptyPageCache()
    #expect(cpu.hasSameState(as: before))
    cpu[r: 31] = 1
    #expect(!cpu.hasSameState(as: before))
    cpu[r: 31] = before[r: 31]
    cpu[f: 31] = 1
    #expect(!cpu.hasSameState(as: before))
}
