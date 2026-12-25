import Testing
@testable import i860Xp

/// The XP's 16 KB instruction cache, observed through words rewritten in memory
/// without ITI: cached words remain unchanged until their line is invalidated.
@Suite struct WideInstructionCacheTests {
    /// A processor of `model` with 16 KB of numbered words at $1000; every word then rewritten.
    static func fetchedThenRewritten(_ model: i860XpModel, lines: Int) -> (i860Xp, TestBus) {
        var (cpu, bus) = machine([])
        cpu.reset(interruptPin: false, model: model); cpu.pc = 0x1000
        let words = (0..<UInt32(lines * 2)).map { $0 + 1 }
        bus.load(words, at: 0x1000)
        for line in 0..<lines { _ = cpu.instruction(at: 0x1000 + UInt32(line) * 8, memory: &bus) }
        bus.load(words.map { $0 | 0x8000_0000 }, at: 0x1000)
        return (cpu, bus)
    }

    /// How many of the first `lines` pairs still come back as first fetched, looked at newest
    /// first so that the refill of a missed line cannot push out one not yet looked at.
    static func stillCached(_ cpu: inout i860Xp, _ bus: inout TestBus, lines: Int) -> Int {
        (0..<lines).reversed().filter { cpu.instruction(at: 0x1000 + UInt32($0) * 8, memory: &bus) == UInt32($0 * 2 + 1) }.count
    }

    @Test(arguments: [i860XpModel.n11, .n10]) func everyModelSelectionHoldsSixteenKilobytes(model: i860XpModel) {
        var (cpu, bus) = Self.fetchedThenRewritten(model, lines: 2048)
        #expect(Self.stillCached(&cpu, &bus, lines: 2048) == 2048)
    }

    @Test func aFullSetReplacesByTheCounter() {
        var (cpu, bus) = machine([])
        cpu.reset(interruptPin: false, model: .n11)
        let stride: UInt32 = 128 * 32          // same set
        for k in 0..<6 as Range<UInt32> { bus.load([k + 1, 0], at: 0x1000 + k * stride) }
        // Ways 0-3 fill in order; hits change nothing; then the counter picks way 0, then way 1.
        for k in [0, 1, 2, 3, 0, 4, 5] as [UInt32] { _ = cpu.instruction(at: 0x1000 + k * stride, memory: &bus) }
        let first = WideFetchCache.firstLine(for: 0x1000)
        let tags = (0..<4).map { cpu.wideCache!.storage.tags[first + $0] }
        #expect(tags == [4, 5, 2, 3].map { 0x1000 + $0 * stride | 1 })
    }

    /// dirbase RC 01 (Table 2.4): a miss replaces the way RB names, for cache testing.
    @Test func replacementControlPicksTheWay() {
        var (cpu, bus) = machine([])
        cpu.reset(interruptPin: false, model: .n11)
        cpu[.dirbase] = 1 << 10 | 2 << 8
        let stride: UInt32 = 128 * 32
        for k in 0..<3 as Range<UInt32> {
            bus.load([k + 1, 0], at: 0x1000 + k * stride)
            _ = cpu.instruction(at: 0x1000 + k * stride, memory: &bus)
        }
        let first = WideFetchCache.firstLine(for: 0x1000)
        let tags = (0..<4).map { cpu.wideCache!.storage.tags[first + $0] }
        #expect(tags == [0, 0, 0x1000 + 2 * stride | 1, 0])
    }

    /// §3.2: a miss "fetches an entire 32-byte line".
    @Test func aMissFillsTheWholeLine() {
        var (cpu, bus) = machine([])
        bus.load((1...16).map { UInt32($0) }, at: 0x1000)
        #expect(cpu.instruction(at: 0x1010, memory: &bus) == 5)
        bus.load([UInt32](repeating: 99, count: 16), at: 0x1000)
        for word in 0..<8 as Range<UInt32> { #expect(cpu.instruction(at: 0x1000 + word * 4, memory: &bus) == word + 1) }
        #expect(cpu.instruction(at: 0x1020, memory: &bus) == 99)
    }

    /// §3.2.2: a line reached through a second virtual address replaces itself.
    @Test func anAliasedLineIsHeldOnce() {
        let pair = FetchedPair(pair: 0, address: 0)
        var cache = WideFetchCache()
        cache.insert((pair, pair, pair, pair), address: 0x1000, physical: 0x5000)
        cache.insert((pair, pair, pair, pair), address: 0x2000, physical: 0x5000)
        #expect(cache.lookup(0x1000) == nil && cache.lookup(0x2018) != nil)
        #expect(cache.snoop(0x501C, invalidate: true) && !cache.snoop(0x5000, invalidate: false))
    }

    @Test func itiEmptiesItAndCopiesKeepTheirOwnLines() {
        var (cpu, bus) = Self.fetchedThenRewritten(.n11, lines: 4)
        var copy = cpu
        // A fill in the copy changes only the copy.
        bus.load([7, 8], at: 0x1000 + 128 * 32)
        _ = copy.instruction(at: 0x1000 + 128 * 32, memory: &bus)
        #expect(cpu.wideCache!.storage.tags[1] == 0)
        #expect(copy.wideCache!.storage.tags[1] == 0x1000 + 128 * 32 | 1)
        cpu.flushFetchCache()
        #expect(cpu.wideCache == nil)
        #expect(Self.stillCached(&cpu, &bus, lines: 4) == 0)
        #expect(Self.stillCached(&copy, &bus, lines: 4) == 4)
    }

    /// Default construction and explicit XP reset execute the same cached loop.
    @Test func defaultAndExplicitXPExecuteTheSameLoop() {
        let program = Asm.li(0x10, 2) + [Asm.addsi(-1, 2, 2), Asm.addui(3, 4, 4), Asm.bte(2, 0, 2), Asm.br(-4), Asm.nop, Asm.br(-1), Asm.nop]
        var (defaultCPU, defaultBus) = machine(program)
        var (xp, xpBus) = machine(program)
        xp.reset(interruptPin: false, model: .n11)
        xp.pc = 0x1000
        for index in 1..<32 { xp[r: index] = 0 }
        defaultCPU.run(memory: &defaultBus, instructions: 500)
        xp.run(memory: &xpBus, instructions: 500)
        #expect(defaultCPU[r: 4] == xp[r: 4] && defaultCPU[r: 4] == 48 && defaultCPU.pc == xp.pc)
    }
}

/// §3.2: software keeps a page out of the XP's instruction cache with CD.
@Test(arguments: [false, true]) func cacheDisabledCodeIsFetchedEveryTime(disabled: Bool) {
    var (cpu, bus) = machine([Asm.nop, Asm.nop])
    cpu.reset(interruptPin: false, model: .n11)
    bus.writeLittleLong(disabled ? 0x0000_00F7 : 0x0000_00E7, at: 0x10000)   // 4 MB page at 0, CD or not
    cpu[.dirbase] = 0x10000 | 1
    #expect(cpu.instruction(at: 0x1000, memory: &bus) == Asm.nop)
    bus.load([Asm.trap, Asm.trap], at: 0x1000)
    #expect(cpu.instruction(at: 0x1000, memory: &bus) == (disabled ? Asm.trap : Asm.nop))
}
