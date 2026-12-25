// Two-level page translation: TLB use, directory and page-table walk with the
// protection rules, accessed/dirty handling and fault recording.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 4: section 4.2.4.5 (accessed and dirty bits), section 4.2.4.6 (protection), section
//   4.2.5 (the translation walk); N11 4 MB pages: N11 data book sections 2.4.4-2.4.5.
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   §4.2.5    the ten-step walk: visit() is steps 1-6 (directory) and 8 (page table), pageWalk()
//             adds step 9 (D clear on a write faults) and step 10 (PFA2:OFFSET).
//   §4.2.4.6  permits(): user reads/writes of supervisor pages trap; writes to W-clear
//             pages trap in user mode, and in supervisor mode only when epsr WP is set.
//   §4.2.4.7  effective protection combines both levels, so a right either entry withholds is withheld.
//   §4.2.4.5  A is set at both levels before the access (visit); D is tested only in the
//             second-level entry and never written by the processor; inside a locked sequence a
//             clear A faults instead of being set.
//   §7.6      the causes of an access fault; mapAddress() answers nil and its caller raises the trap.
// N11 rules, by section of data book 240874-001:
//   §2.4.4, §2.4.5  bit 7 of a directory entry maps a 4 MB page (isLargePage).
// Not from the manual: reading entries at address ^ 4 is the NeXTdimension's lane wiring (the
// board's memory is most-significant-byte-first and the processor's byte lanes reach it reversed
// within eight bytes: MacXT's NeXTdimension specification,
// Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md, section 4.13), and the translation cache
// is this package's policy. See Documentation/Processor-core.md.

@usableFromInline enum PageTranslator {

    /// The two levels of the walk; each picks a 10-bit index out of the virtual address.
    @usableFromInline enum Level {
        case directory, page

        @inlinable var indexShift: UInt32 { self == .directory ? 22 : 12 }

        /// Where this level's entry lives, given the frame of the table that holds it.
        @inlinable func slot(in tableFrame: UInt32, for address: UInt32) -> UInt32 {
            (tableFrame & 0xFFFF_F000) | ((address >> indexShift) & 0x3FF) << 2
        }
    }

    @inlinable @inline(__always) static func page(_ address: UInt32) -> UInt32 { address >> 12 }
    @inlinable @inline(__always) static func offset(_ address: UInt32) -> UInt32 { address & 0xFFF }

    /// Page plus the current U and WP, so a recent-page hit never crosses a mode change.
    @inlinable @inline(__always) static func pageKey(_ cpu: inout i860Xp, _ address: UInt32) -> UInt32 {
        var key = address & 0xFFFF_F000
        if cpu.c[.psr] & Consts.psrU != 0 { key |= 1 }
        if cpu.c[.epsr] & Consts.epsrWP != 0 { key |= 2 }
        return key
    }

    // MARK: permission

    /// Whether an entry lets the access through (§4.2.4.6). A user access needs U; a write needs
    /// W, except in supervisor mode with epsr WP clear.
    @inlinable @inline(__always) static func permits(_ cpu: inout i860Xp, _ entry: UInt32, write: Bool) -> Bool {
        let user = cpu.c.psr(Consts.psrU)
        var needed: UInt32 = user ? Consts.pageUser : 0
        if write && (user || cpu.c[.epsr] & Consts.epsrWP != 0) { needed |= Consts.pageWritable }
        return entry & needed == needed
    }

    // MARK: translation

    /// The physical address, or nil for a translation fault. Whoever asked raises the trap: DAT
    /// for data, IAT for instructions.
    @inlinable static func mapAddress<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, write: Bool,
                                                   memory: inout Bus) -> UInt32? {
        cpu.faultAddress = address
        guard let cached = cachedTranslation(&cpu, page(address)) else {
            return pageWalk(&cpu, address, write: write, memory: &memory)
        }
        guard permits(&cpu, cached.flags, write: write), !write || cached.flags & Consts.pageDirty != 0 else { return nil }
        return cached.frame & 0xFFFF_F000 | offset(address)
    }

    /// Page-table longs are stored little-endian on the MSB-first bus, whatever BE says.
    @inlinable @inline(__always) static func tableEntry<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) -> UInt32 {
        memory.longRead(at: address ^ 4)
    }

    /// One level of the walk, §4.2.5 steps 1-6 (and 8): the entry with A set, or nil.
    @inlinable static func visit<Bus: i860XpBus>(_ cpu: inout i860Xp, _ level: Level, tableFrame: UInt32,
                                               _ address: UInt32, write: Bool, memory: inout Bus) -> UInt32? {
        let location = level.slot(in: tableFrame, for: address)
        let entry = tableEntry(&cpu, location, memory: &memory)
        guard entry & Consts.pagePresent != 0, permits(&cpu, entry, write: write) else { return nil }
        // N11 4 MB page: its directory entry's D bit is tested, before A is set.
        if write, level == .directory, isLargePage(&cpu, entry), entry & Consts.pageDirty == 0 { return nil }
        if entry & Consts.pageAccessed != 0 { return entry }
        // Step 5: within a locked sequence software has to set A.
        guard cpu.lockState == .none else { return nil }
        // N11 §3.3.3: the paging unit's write is snooped by the data cache for invalidation.
        DataCacheUnit.snoop(&cpu, location ^ 4, invalidate: true, memory: &memory)
        memory.writeLong(entry | Consts.pageAccessed, at: location ^ 4)
        return entry | Consts.pageAccessed
    }

    /// Bit 7 of a directory entry selects a 4 MB page on the N11; on the N10 it is reserved.
    @inlinable @inline(__always) static func isLargePage(_ cpu: inout i860Xp, _ entry: UInt32) -> Bool {
        entry & Consts.pdeLargePage != 0
    }

    @inlinable static func pageWalk<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, write: Bool,
                                                    memory: inout Bus) -> UInt32? {
        guard let directory = visit(&cpu, .directory, tableFrame: cpu.c[.dirbase], address, write: write, memory: &memory)
        else { return nil }
        if isLargePage(&cpu, directory) {
            // The directory entry alone gives frame (bits 31..22) and attributes; it goes into
            // the 4 MB TLB.
            return remember(&cpu, address, flags: directory & Consts.pageAttributes,
                            frame: directory & 0xFFC0_0000 | address & 0x003F_F000, large: true)
        }
        guard let leaf = visit(&cpu, .page, tableFrame: directory, address, write: write, memory: &memory),
              !write || leaf & Consts.pageDirty != 0 else { return nil }
        // §4.2.4.7: a right the directory entry withholds is withheld from the page.
        let withheld = ~directory & (Consts.pageUser | Consts.pageWritable)
        return remember(&cpu, address, flags: leaf & Consts.pageAttributes & ~withheld, frame: leaf & 0xFFFF_F000)
    }

    /// A finished walk goes into the TLB; the recent-page shortcuts may now be stale.
    @inlinable static func remember(_ cpu: inout i860Xp, _ address: UInt32, flags: UInt32, frame: UInt32,
                                    large: Bool = false) -> UInt32 {
        cpu.readPageMemo.wipe()
        cpu.writePageMemo.wipe()
        cpu.fetchPageMemo.wipe()
        // RC 01 (dirbase bits 11..10): cache testing, the miss replaces way RB (bits 9..8).
        let way: Int? = cpu.c[.dirbase] >> 10 & 3 == 1 ? Int(cpu.c[.dirbase] >> 8 & 3) : nil
        if large {
            cpu.pageCache.insertLarge(page: page(address), flags: flags, frame: frame, way: way)
        } else {
            cpu.pageCache.insertAssociative(page: page(address), flags: flags, frame: frame, way: way)
        }
        return frame | offset(address)
    }

    /// XP uses four-way TLBs for small and large pages.
    @inlinable @inline(__always) static func cachedTranslation(_ cpu: inout i860Xp, _ page: UInt32) -> (flags: UInt32, frame: UInt32)? {
        return cpu.pageCache.findAssociative(page: page) ?? cpu.pageCache.findLarge(page: page)
    }
}
