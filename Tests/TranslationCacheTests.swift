import Testing
@testable import i860Xp

@Suite struct TranslationCacheTests {
    @Test func entriesKeepTheirOwnFrameAndPermissions() {
        var cache = PageCache()
        for page: UInt32 in 0..<64 {
            let flags: UInt32 = page.isMultiple(of: 2) ? 0x47 : 0x01
            cache.insert(page: page, flags: flags, frame: (page + 128) << 12)
        }
        for page: UInt32 in 0..<64 {
            let found = cache.find(page: page)
            #expect(found?.frame == (page + 128) << 12)
            #expect(found?.flags == (page.isMultiple(of: 2) ? 0x47 : 0x01))
        }
    }

    @Test func aDifferentPageNeverReturnsAnotherPagesFrame() {
        var cache = PageCache()
        cache.insert(page: 0x403, flags: 0x47, frame: 0x20000)
        #expect(cache.find(page: 0x803) == nil)
        #expect(cache.find(page: 0x404) == nil)
        #expect(cache.find(page: 0x403)?.frame == 0x20000)
    }

    @Test func collisionReplacesTheWholeEntry() {
        var cache = PageCache()
        cache.insert(page: 0, flags: 0x47, frame: 0x20000)
        cache.insert(page: 65, flags: 0x01, frame: 0x30000)
        #expect(cache.find(page: 0) == nil)
        #expect(cache.find(page: 65)?.frame == 0x30000)
        #expect(cache.find(page: 65)?.flags == 0x01)
    }

    @Test func invalidationDiscardsEveryCachedPage() {
        var cache = PageCache()
        for page: UInt32 in 0..<256 {
            cache.insert(page: page, flags: 0x47, frame: page << 12)
        }
        cache.empty()
        for page: UInt32 in 0..<256 {
            #expect(cache.find(page: page) == nil)
        }
        cache.insert(page: 0, flags: 0x01, frame: 0x80000)
        #expect(cache.find(page: 0)?.frame == 0x80000)
    }
}

/// The N11's four-way TLB (data book 240874-001, §3.1, §3.2.3, Table 2.4).
@Suite struct AssociativeTranslationCacheTests {
    @Test func fourPagesShareASetAndTheCounterReplaces() {
        var cache = PageCache()
        // Pages 0x10, 0x20, ... all fall in set 0.
        for k: UInt32 in 1...4 { cache.insertAssociative(page: k << 4, flags: k, frame: k << 12, way: nil) }
        #expect((1...4 as ClosedRange<UInt32>).allSatisfy { cache.findAssociative(page: $0 << 4)?.flags == $0 })
        cache.insertAssociative(page: 5 << 4, flags: 5, frame: 5 << 12, way: nil)   // counter 0: way 0
        #expect(cache.findAssociative(page: 1 << 4) == nil && cache.findAssociative(page: 5 << 4)?.frame == 5 << 12)
        cache.insertAssociative(page: 3 << 4, flags: 9, frame: 9 << 12, way: nil)   // already held: updated in place
        cache.insertAssociative(page: 7 << 4, flags: 7, frame: 7 << 12, way: nil)   // counter 1: way 1
        #expect((0..<4).map { cache.entries[$0].tag } == [5 << 4, 7 << 4, 3 << 4, 4 << 4])
        #expect(cache.findAssociative(page: 3 << 4)?.flags == 9)
        cache.insertAssociative(page: 6 << 4, flags: 6, frame: 6 << 12, way: 3)     // RC 01: way RB
        #expect(cache.findAssociative(page: 4 << 4) == nil && cache.findAssociative(page: 6 << 4) != nil)
    }

    /// Through the walk: with RC 01 and RB 1, pages land in way 1 of their set.
    @Test func theWalkHonoursReplacementControl() {
        var (cpu, bus) = machine([])
        cpu.reset(interruptPin: false, model: .n11)
        bus.writeLittleLong(0x0001_1067, at: 0x10000)      // DIR 0: page table at $11000, P W U A D
        for page: UInt32 in [3, 0x13] { bus.writeLittleLong(page << 12 | 0x67, at: 0x11000 + page * 4) }
        cpu[.dirbase] = 0x10000 | 1 | 1 << 10 | 1 << 8
        _ = PageTranslator.mapAddress(&cpu, 0x3000, write: false, memory: &bus)
        #expect(cpu.pageCache.entries[3 * 4 + 1].tag == 3)
        _ = PageTranslator.mapAddress(&cpu, 0x13000, write: false, memory: &bus)   // page 0x13, set 3
        #expect(cpu.pageCache.entries[3 * 4 + 1].tag == 0x13 && cpu.pageCache.findAssociative(page: 3) == nil)
    }
}

/// The N11's separate 4 MB-page TLB (data book 240874-001, §3.1, Figure 3.2).
@Suite struct LargePageTranslationCacheTests {
    @Test func oneEntryCoversTheWholeFourMegabytes() {
        var cache = PageCache()
        cache.insertLarge(page: 0x401, flags: 7, frame: 0x0880_0000 | 0x1000, way: nil)   // 4 MB page 1
        #expect(cache.findLarge(page: 0x400)?.frame == 0x0880_0000)
        #expect(cache.findLarge(page: 0x7FF)?.frame == 0x08BF_F000 && cache.findLarge(page: 0x7FF)?.flags == 7)
        #expect(cache.findLarge(page: 0x800) == nil && cache.findAssociative(page: 0x401) == nil)
    }

    @Test func itsSetsFillThenTheCounterReplaces() {
        var cache = PageCache()
        // 4 MB pages 0, 4, 8, 12, 16 share set 0.
        for k: UInt32 in 0..<5 { cache.insertLarge(page: k * 4 << 10, flags: k, frame: k << 22, way: nil) }
        #expect(cache.findLarge(page: 0) == nil && cache.findLarge(page: 16 << 10)?.flags == 4)
        #expect((1..<4 as Range<UInt32>).allSatisfy { cache.findLarge(page: $0 * 4 << 10)?.flags == $0 })
        cache.insertLarge(page: 20 << 10, flags: 5, frame: 5 << 22, way: 2)            // RC 01: way RB
        #expect(cache.findLarge(page: 8 << 10) == nil && cache.findLarge(page: 20 << 10) != nil)
        cache.insertLarge(page: 24 << 10, flags: 6, frame: 6 << 22, way: nil)          // counter 1: way 1
        #expect(cache.findLarge(page: 4 << 10) == nil && cache.findLarge(page: 16 << 10) != nil)
    }

    /// Through the walk: a 4 MB page lands in the 4 MB TLB, so 4 KB pages do not push it out,
    /// and it keeps translating after its directory entry changes until ITI.
    @Test func theWalkUsesItAndITIEmptiesIt() {
        var (cpu, bus) = machine([])
        cpu.reset(interruptPin: false, model: .n11)
        bus.writeLittleLong(0x0000_00E7, at: 0x10000)      // DIR 0: 4 MB page at 0, P W U A D
        cpu[.dirbase] = 0x10000 | 1
        #expect(PageTranslator.mapAddress(&cpu, 0x1234, write: false, memory: &bus) == 0x1234)
        #expect(cpu.pageCache.findLarge(page: 0x3FF) != nil && cpu.pageCache.findAssociative(page: 1) == nil)
        bus.writeLittleLong(0x0080_00E7, at: 0x10000)      // remapped to 8 MB, TLB not told
        #expect(PageTranslator.mapAddress(&cpu, 0x3F_0000, write: false, memory: &bus) == 0x3F_0000)
        cpu[r: 9] = Consts.dirbaseITI | 0x10000 | 1
        cpu.storeControl(Asm.stc(9, .dirbase))
        #expect(PageTranslator.mapAddress(&cpu, 0x3F_0000, write: false, memory: &bus) == 0xBF_0000)
    }
}
