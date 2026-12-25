import Testing
@testable import i860Xp

/// Section 4.2.5 gives the walk as ten numbered steps, and section 4.2.4.7 says why
/// there are two levels to check rather than one: "for any one page, the protection
/// attributes of its page directory entry may differ from those of its page table
/// entry. The i860 microprocessor computes the effective protection attributes for a
/// page by examining the protection attributes in both the directory and the page
/// table."
///
/// These tests put the two levels in disagreement, which is the only way to tell a
/// core that checks both from one that checks the second and trusts the first.
@Suite struct TranslationAlgorithmTests {
    static let DAT: UInt32 = 1 << 11
    static let IAT: UInt32 = 1 << 10

    /// Directory at 0x10000; the code at 0x1000 is mapped one to one through a table
    /// at 0x12000; virtual 0x400000 maps to 0x20000 through a table at 0x11000 whose
    /// entries the caller chooses.
    static func paged(_ program: [UInt32], directory: UInt32, page: UInt32,
                      user: Bool = false, writeProtect: Bool = false) -> (i860Xp, TestBus) {
        var (cpu, bus) = machine(program)
        bus.writeLittleLong(0x12000 | 0x07, at: 0x10000)        // the code's directory entry
        bus.writeLittleLong(0x01000 | 0x67, at: 0x12004)        // the code page itself
        bus.writeLittleLong(0x11000 | directory, at: 0x10004)   // the entry under test
        bus.writeLittleLong(0x20000 | page, at: 0x11000)        // and the page under it
        cpu[.dirbase] = 0x10000 | 1
        if user { cpu[.psr] |= 0x40 }
        if writeProtect { cpu[.epsr] |= 1 << 14 }
        return (cpu, bus)
    }

    /// Step 4 is applied at both levels: a supervisor-only directory entry refuses a
    /// user-mode access even when the page below it says user.
    @Test func aSupervisorDirectoryRefusesAUserPage() {
        let program = Asm.li(0x0040_0000, 2) + [Asm.ldl(0, 2, 4), Asm.nop, Asm.nop]
        // directory: present, writable, supervisor. page: present, writable, user.
        var (cpu, bus) = Self.paged(program, directory: 0x03, page: 0x67, user: true)
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)
    }

    /// Step 3 likewise: a read-only directory entry refuses a write to a writable page.
    @Test func aReadOnlyDirectoryRefusesAWritablePage() {
        let program = Asm.li(0x0040_0000, 2) + [Asm.stl(2, 0, 2), Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(program, directory: 0x05, page: 0x67, user: true)
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)

        // The same pair of entries allows the write in supervisor mode with WP clear,
        // which is section 4.2.4.6's rule rather than this one.
        (cpu, bus) = Self.paged(program, directory: 0x05, page: 0x67)
        step(&cpu, &bus, 4)
        #expect(cpu.pc != 0xFFFF_FF00)
    }

    /// And with WP set, supervisor mode is refused too.
    @Test func writeProtectBringsSupervisorUnderTheSameRule() {
        let program = Asm.li(0x0040_0000, 2) + [Asm.stl(2, 0, 2), Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(program, directory: 0x05, page: 0x67, writeProtect: true)
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)
    }

    /// Step 6 is applied at both levels: both accessed bits are written, and the
    /// entries are left otherwise as they were.
    @Test func bothLevelsGetTheirAccessedBit() {
        let program = Asm.li(0x0040_0000, 2) + [Asm.ldl(0, 2, 4), Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(program, directory: 0x07, page: 0x47)
        step(&cpu, &bus, 4)
        #expect(bus.readLittleLong(at: 0x10004) == 0x11000 | 0x27, "the directory's A bit")
        #expect(bus.readLittleLong(at: 0x11000) == 0x20000 | 0x67, "and the page's")
    }

    /// Step 9 comes after both levels have been checked, and only for a write:
    /// "if D in the PTE is clear and the operation is a write, generate a data-access
    /// fault". A read of the same page is fine.
    @Test func theDirtyBitStopsOnlyWrites() {
        let read = Asm.li(0x0040_0000, 2) + [Asm.ldl(0, 2, 4), Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(read, directory: 0x07, page: 0x27)   // present, A, no D
        step(&cpu, &bus, 4)
        #expect(cpu.pc != 0xFFFF_FF00, "a read of a clean page is allowed")

        let write = Asm.li(0x0040_0000, 2) + [Asm.stl(2, 0, 2), Asm.nop, Asm.nop]
        (cpu, bus) = Self.paged(write, directory: 0x07, page: 0x27)
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0, "a write is not")
    }

    /// The dirty bit of a *directory* entry is not tested — section 4.2.4.5: "the dirty
    /// bit in directory entries is not tested by the i860 microprocessor".
    @Test func theDirectorysDirtyBitIsNotTested() {
        let program = Asm.li(0x0040_0000, 2) + [Asm.stl(2, 0, 2), Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(program, directory: 0x27, page: 0x67)  // no D above
        step(&cpu, &bus, 4)
        #expect(cpu.pc != 0xFFFF_FF00)
    }

    /// What the TLB keeps has to be the combination, not the second level alone:
    /// after one access has walked the tables, a second must still be refused by the
    /// directory's restriction.
    @Test func theCacheRemembersTheDirectorysRestriction() {
        // Two accesses to the same page: the first walks the tables, the second finds
        // what the walk cached. They run in one cycle each side of the pair boundary,
        // so the trap is identified by the address in fir rather than by stepping.
        let program = Asm.li(0x0040_0000, 2) + [Asm.ldl(0, 2, 4), Asm.stl(2, 8, 2),
                                                Asm.nop, Asm.nop]
        var (cpu, bus) = Self.paged(program, directory: 0x05, page: 0x67, user: true)
        bus.writeLittleLong(0xC0FFEE, at: 0x20000)
        step(&cpu, &bus, 4)
        #expect(cpu[r: 4] == 0xC0FFEE, "the load was allowed: both levels permit reading")
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.psr] & Self.DAT != 0)
        #expect(cpu[.fir] == 0x100C,
                "and the store was refused by the directory's read-only bit, out of the cache")
    }

    /// An instruction fetch through an absent page is an instruction-access fault,
    /// not a data one (section 4.2.6 and section 7.5).
    @Test func aFetchThroughAnAbsentPageIsAnInstructionFault() {
        let program = [Asm.br(0x1000), Asm.nop, Asm.nop, Asm.nop]   // far out of the mapped page
        var (cpu, bus) = Self.paged(program, directory: 0x07, page: 0x67)
        step(&cpu, &bus, 4)
        #expect(cpu.pc == 0xFFFF_FF00)
        #expect(cpu[.psr] & Self.IAT != 0, "IAT, not DAT")
    }
}
