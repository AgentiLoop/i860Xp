// 64-slot direct-mapped page-translation cache and the one-entry recent-page
// shortcut used by data accesses.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 4 (TLB); page 3-6 (dirbase ITI flush).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Not architectural: the TLB geometry is this package's policy. The manual's requirements are
//   that ITI (page 3-6) and RESET (Table 7-2) flush it.
// N11 rules, by section of data book 240874-001:
//   §3.1      the 4 KB TLB has 64 entries, four-way set associative (findAssociative).
//   §3.2.3    replacement: first invalid way, then a pseudorandom counter (this package's two-bit
//             count); Table 2.4 RC 01 replaces way RB.
//   §3.1, Figure 3.2  4 MB pages have their own TLB: 16 entries, four-way (findLarge); both TLBs
//             are looked up for every translation.

/// One remembered translation: the page it is for, its frame and its combined PTE flags,
/// side by side so a lookup touches one cache line.
@usableFromInline struct PageEntry: Sendable {
    @usableFromInline var tag: UInt32, frame: UInt32, flags: UInt32

    @inlinable init(tag: UInt32, frame: UInt32, flags: UInt32) {
        (self.tag, self.frame, self.flags) = (tag, frame, flags)
    }
}

/// Remembered page→frame mappings: 64 entries held inline (no heap storage) and read in
/// place, so a hit loads one 12-byte entry instead of copying whole lane vectors.
/// A tag of all ones marks a vacant slot; no real page number (20 bits) can equal it.
@usableFromInline struct PageCache: Sendable {
    @usableFromInline static let vacant: UInt32 = ~0
    @usableFromInline static let slots = 64
    @usableFromInline typealias Slots = Bank<X8<X8<PageEntry>>, PageEntry>

    @usableFromInline var entries = Slots(X8(repeating: X8(repeating: PageEntry(tag: PageCache.vacant, frame: 0, flags: 0))))
    /// N11 replacement counter (two bits), zeroed by RESET and ITI with the rest of the TLB.
    @usableFromInline var counter = 0
    /// N11: the separate 4 MB-page TLB, 16 entries as 4 sets of 4 ways (§3.1, Figure 3.2).
    /// Tagged by the 4 MB page number (address bits 31..22); the frame is bits 31..22.
    @usableFromInline typealias LargeSlots = Bank<X4<X4<PageEntry>>, PageEntry>
    @usableFromInline var large = LargeSlots(X4(repeating: X4(repeating: PageEntry(tag: PageCache.vacant, frame: 0, flags: 0))))
    @usableFromInline var largeCounter = 0

    @inlinable init() {}

    /// Folds the upper page bits onto the lower six so neighbouring regions spread out.
    @inlinable @inline(__always) static func home(of page: UInt32) -> Int {
        Int(truncatingIfNeeded: (page ^ page >> 6) & UInt32(slots - 1))
    }

    @inlinable @inline(__always) mutating func find(page: UInt32) -> (flags: UInt32, frame: UInt32)? {
        let entry = entries[Self.home(of: page)]
        guard entry.tag == page else { return nil }
        return (entry.flags, entry.frame)
    }

    @inlinable mutating func insert(page: UInt32, flags: UInt32, frame: UInt32) {
        entries[Self.home(of: page)] = PageEntry(tag: page, frame: frame, flags: flags)
    }

    // MARK: the N11's four-way TLB (data book 240874-001, §3.1, §3.2.3, Table 2.4)

    /// 16 sets of four ways over the same 64 entries; the set is the page's low four bits.
    @inlinable @inline(__always) static func firstWay(of page: UInt32) -> Int { Int(truncatingIfNeeded: page & 15) * 4 }

    @inlinable mutating func findAssociative(page: UInt32) -> (flags: UInt32, frame: UInt32)? {
        let base = Self.firstWay(of: page)
        for way in 0..<4 {
            let entry = entries[base + way]
            if entry.tag == page { return (entry.flags, entry.frame) }
        }
        return nil
    }

    /// Into `way` when given (RC 01), else the first vacant way, else the counter's.
    @inlinable mutating func insertAssociative(page: UInt32, flags: UInt32, frame: UInt32, way chosen: Int?) {
        let base = Self.firstWay(of: page)
        let way: Int
        if let chosen {
            way = chosen
        } else if let held = (0..<4).first(where: { entries[base + $0].tag == page || entries[base + $0].tag == Self.vacant }) {
            way = held
        } else {
            way = counter
            counter = (counter + 1) & 3
        }
        entries[base + way] = PageEntry(tag: page, frame: frame, flags: flags)
    }

    /// The 4 MB TLB's entry for the 4 KB page `page`, as that page's frame.
    @inlinable mutating func findLarge(page: UInt32) -> (flags: UInt32, frame: UInt32)? {
        let tag = page >> 10, base = Int(truncatingIfNeeded: tag & 3) * 4
        for way in 0..<4 {
            let entry = large[base + way]
            if entry.tag == tag { return (entry.flags, entry.frame | (page & 0x3FF) << 12) }
        }
        return nil
    }

    /// A 4 MB page into its set: `way` when given (RC 01), else the way already holding it or
    /// the first vacant one, else the counter's.
    @inlinable mutating func insertLarge(page: UInt32, flags: UInt32, frame: UInt32, way chosen: Int?) {
        let tag = page >> 10, base = Int(truncatingIfNeeded: tag & 3) * 4
        let way: Int
        if let chosen {
            way = chosen
        } else if let held = (0..<4).first(where: { large[base + $0].tag == tag || large[base + $0].tag == Self.vacant }) {
            way = held
        } else {
            way = largeCounter
            largeCounter = (largeCounter + 1) & 3
        }
        large[base + way] = PageEntry(tag: tag, frame: frame & 0xFFC0_0000, flags: flags)
    }

    @inlinable mutating func empty() {
        self = PageCache()
    }
}

/// The last page a read (or a write) went through, keyed by page, U and WP so a mode change misses.
@usableFromInline struct PageMemo: Sendable {
    @usableFromInline var key: UInt32 = PageCache.vacant
    @usableFromInline var frame: UInt32 = 0
    /// The page's WT and CD bits, for the N11 data cache.
    @usableFromInline var flags: UInt32 = 0

    @inlinable init() {}

    @inlinable init(key: UInt32, frame: UInt32, flags: UInt32 = 0) { (self.key, self.frame, self.flags) = (key, frame, flags) }

    @inlinable mutating func wipe() { self = PageMemo() }
}
