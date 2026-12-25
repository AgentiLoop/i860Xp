import Testing
@testable import i860Xp

/// How much of an immediate address offset reaches the adder, from Appendix B.
///
/// Page B-2, for ld and st: "when src1 is immediate and bit 28 is set, bit zero of the
/// immediate value is forced to zero". Page B-3, for fld, fst, pfld, pst and flush:
/// "bits zero and one of the immediate value are forced to zero to maintain alignment.
/// When bit one of the immediate value is clear, bit two is also forced to zero."
///
/// Those are the only bits forced. Masking an offset to the width of its operand —
/// which is the obvious thing to do and the wrong thing — hides addresses the hardware
/// really forms, and section 7.6 is what deals with them.
///
/// The address an instruction forms is observed with the data breakpoint, which
/// compares addresses and is therefore not confused by byte order.
@Suite struct AddressOffsetTests {
    static let DAT: UInt32 = 1 << 11
    static let BR: UInt32 = 1 << 0

    /// Runs one instruction with a breakpoint on `watched` and says whether it matched.
    static func accesses(_ opword: UInt32, base: UInt32, watched: UInt32) -> Bool {
        var (cpu, bus) = machine([opword, Asm.nop, Asm.nop])
        cpu[r: 2] = base
        cpu[.db] = watched
        cpu[.psr] = BR
        step(&cpu, &bus, 1)
        return cpu.pc == 0xFFFF_FF00 && cpu[.psr] & DAT != 0
    }

    /// ld.l keeps bit one of its offset: 0x43 becomes 0x42, not 0x40. The address is
    /// then misaligned, which is section 7.6's affair and not the offset's.
    @Test func aLongLoadKeepsBitOneOfItsOffset() {
        var (cpu, bus) = machine([Asm.imm(0x05, 0x43, 2, 3), Asm.nop, Asm.nop])
        cpu[r: 2] = 0
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)

        // 0x41 loses only bit zero, so the access is to 0x40 and is aligned.
        #expect(Self.accesses(Asm.imm(0x05, 0x41, 2, 3), base: 0, watched: 0x40))
        #expect(!Self.accesses(Asm.imm(0x05, 0x41, 2, 3), base: 0, watched: 0x50))
    }

    /// A short load — bit 28 set, bit zero of the immediate clear — also loses bit
    /// zero only, and 0x42 is where it reads.
    @Test func aShortLoadLosesOnlyBitZero() {
        #expect(Self.accesses(Asm.imm(0x05, 0x42, 2, 3), base: 0, watched: 0x42))
    }

    /// A byte load has bit 28 clear, so nothing is forced at all.
    @Test func aByteLoadKeepsEveryBit() {
        #expect(Self.accesses(Asm.imm(0x01, 0x43, 2, 3), base: 0, watched: 0x43))
        #expect(!Self.accesses(Asm.imm(0x01, 0x43, 2, 3), base: 0, watched: 0x42))
    }

    /// A store's offset is the split one, and the same rule applies to it.
    @Test func aLongStoreKeepsBitOneToo() {
        // split(0x07, 0x42, src1, src2) puts 0x42 in the offset; bit 0 is then set by
        // `low` to make it a 32-bit store, and bit 0 is the bit that is forced away.
        var (cpu, bus) = machine([Asm.split(0x07, 0x42, 3, 2, low: 1), Asm.nop, Asm.nop])
        cpu[r: 2] = 0
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)   // 0x42: misaligned
    }

    /// The size bits of a wide access are bits one and two, as page B-3 tabulates
    /// them: 00 is 64 bits, 01 is 128, and 1x is 32.
    @Test func theSizeBitsAreBitOneAndBitTwo() {
        #expect(i860Xp.fpWidth(Asm.imm(0x09, 0x40, 2, 4)) == 8)     // bit1 0, bit2 0
        #expect(i860Xp.fpWidth(Asm.imm(0x09, 0x44, 2, 4)) == 16)    // bit1 0, bit2 1
        #expect(i860Xp.fpWidth(Asm.imm(0x09, 0x42, 2, 4)) == 4)     // bit1 1, bit2 0
        #expect(i860Xp.fpWidth(Asm.imm(0x09, 0x46, 2, 4)) == 4)     // bit1 1, bit2 1
    }

    /// A 128-bit operand has bit one clear, so bit two of its offset goes and bit
    /// three stays: 0x4C becomes 0x48, which is eight bytes off a sixteen-byte
    /// boundary and traps. Masking to the operand's width would have read 0x40 and
    /// never noticed.
    @Test func aQuadLoadKeepsBitThree() {
        var (cpu, bus) = machine([Asm.imm(0x09, 0x4C, 2, 4), Asm.nop, Asm.nop])
        cpu[r: 2] = 0
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)

        // 0x44 is the same instruction with bit three clear: the access is to 0x40.
        #expect(Self.accesses(Asm.imm(0x09, 0x44, 2, 4), base: 0, watched: 0x40))
    }

    /// A 32-bit floating-point operand has bit one set, so only bits zero and one go
    /// and bit two reaches the adder.
    @Test func aSingleLoadKeepsBitTwo() {
        #expect(Self.accesses(Asm.imm(0x09, 0x46, 2, 4), base: 0, watched: 0x44))
    }

    /// "In user mode, execution of flush is suppressed" (section 5.13), so its
    /// autoincrement does not happen either.
    @Test func flushIsSuppressedInUserMode() {
        var (cpu, bus) = machine([Asm.imm(0x0D, 0x21, 2, 0), Asm.nop, Asm.nop])
        cpu[r: 2] = 0x100
        step(&cpu, &bus, 1)
        #expect(cpu[r: 2] == 0x120)              // supervisor: the base moves on

        (cpu, bus) = machine([Asm.imm(0x0D, 0x21, 2, 0), Asm.nop, Asm.nop])
        cpu[r: 2] = 0x100
        cpu[.psr] = 1 << 6                        // U
        step(&cpu, &bus, 1)
        #expect(cpu[r: 2] == 0x100)              // user: nothing happens
    }
}
