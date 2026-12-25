import Testing
@testable import i860Xp

/// TestBus with KEN# asserted everywhere, so the N11 may cache any line.
struct CachingBus: i860XpBus {
    var memory = TestBus()
    var cacheableLines = true

    mutating func readByte(at address: UInt32) -> UInt8 { memory.readByte(at: address) }
    mutating func readWord(at address: UInt32) -> UInt16 { memory.readWord(at: address) }
    mutating func longRead(at address: UInt32) -> UInt32 { memory.longRead(at: address) }
    mutating func writeByte(_ value: UInt8, at address: UInt32) { memory.writeByte(value, at: address) }
    mutating func writeWord(_ value: UInt16, at address: UInt32) { memory.writeWord(value, at: address) }
    mutating func writeLong(_ value: UInt32, at address: UInt32) { memory.writeLong(value, at: address) }
    mutating func readBootByte(at address: UInt32) -> UInt8 { memory.readBootByte(at: address) }
    mutating func cacheable(at address: UInt32) -> Bool { cacheableLines }
}

/// The N11 data cache, seen as software and the bus see it (data book 240874-001, §3.2).
/// Accesses are made at bus addresses through DataPort, as the load and store instructions do.
@Suite struct DataCacheTests {
    static func xp(_ program: [UInt32] = []) -> (i860Xp, CachingBus) {
        var (cpu, bus) = machine(program)
        cpu.reset(interruptPin: false, model: .n11)
        cpu.pc = 0x1000
        for index in 1..<32 { cpu[r: index] = 0 }
        return (cpu, CachingBus(memory: bus))
    }

    static func read(_ cpu: inout i860Xp, _ bus: inout CachingBus, _ address: UInt32, size: Int = 4,
                     pipelined: Bool = false, access: UInt32 = 0) -> UInt32 {
        cpu.dataAccess = access
        return DataPort.busRead(&cpu, address, size: size, pipelined: pipelined, memory: &bus)
    }

    static func write(_ cpu: inout i860Xp, _ bus: inout CachingBus, _ value: UInt32, _ address: UInt32, size: Int = 4,
                      access: UInt32 = 0) {
        cpu.dataAccess = access
        DataPort.busWrite(&cpu, value, address, size: size, memory: &bus)
    }

    static func state(_ cpu: i860Xp, _ address: UInt32) -> DataCache.State {
        guard let cache = cpu.dataCache, let slot = cache.slot(of: address) else { return .invalid }
        return cache.lines.states[slot]
    }

    @Test func aReadMissFillsAndLaterReadsComeFromTheCache() {
        var (cpu, bus) = Self.xp()
        bus.memory.writeLong(0xAAAA_0001, at: 0x2004)
        #expect(Self.read(&cpu, &bus, 0x2004) == 0xAAAA_0001)
        #expect(Self.state(cpu, 0x2000) == .exclusive)
        bus.memory.writeLong(0xBBBB_0002, at: 0x2004)          // changed behind the cache
        #expect(Self.read(&cpu, &bus, 0x2004) == 0xAAAA_0001)
        #expect(Self.read(&cpu, &bus, 0x2005, size: 1) == 0xAA && Self.read(&cpu, &bus, 0x2006, size: 2) == 0x0001)

        // Without KEN# nothing is cached and every read sees memory.
        bus.cacheableLines = false
        var (plain, plainBus) = Self.xp()
        plainBus.cacheableLines = false
        plainBus.memory.writeLong(1, at: 0x2004)
        #expect(Self.read(&plain, &plainBus, 0x2004) == 1)
        plainBus.memory.writeLong(2, at: 0x2004)
        #expect(Self.read(&plain, &plainBus, 0x2004) == 2 && plain.dataCache == nil)
    }

    @Test func storesHitTheCacheUntilFlushWritesThemBack() {
        var (cpu, bus) = Self.xp()
        bus.memory.writeLong(0x1111_1111, at: 0x2008)
        _ = Self.read(&cpu, &bus, 0x2008)
        Self.write(&cpu, &bus, 0x2222_2222, 0x2008)
        Self.write(&cpu, &bus, 0x5A, 0x2009, size: 1)
        #expect(Self.state(cpu, 0x2000) == .modified)
        #expect(bus.memory.longRead(at: 0x2008) == 0x1111_1111)  // write-back: memory not yet updated
        #expect(Self.read(&cpu, &bus, 0x2008) == 0x225A_2222)
        DataCacheUnit.flush(&cpu, 0x2008, memory: &bus)
        #expect(bus.memory.longRead(at: 0x2008) == 0x225A_2222)
        #expect(Self.state(cpu, 0x2000) == .invalid)
    }

    @Test func aStoreMissGoesToTheBusAndAllocatesNothing() {
        var (cpu, bus) = Self.xp()
        Self.write(&cpu, &bus, 0x1234_5678, 0x3000)
        #expect(bus.memory.longRead(at: 0x3000) == 0x1234_5678)
        #expect(Self.state(cpu, 0x3000) == .invalid)
    }

    @Test func pageAttributesChooseCachingAndWriteThrough() {
        var (cpu, bus) = Self.xp()
        // CD: a miss is not filled.
        bus.memory.writeLong(7, at: 0x4000)
        _ = Self.read(&cpu, &bus, 0x4000, access: Consts.pageCacheDisable)
        #expect(Self.state(cpu, 0x4000) == .invalid)
        // ...but a line already cached serves a CD access (cache state wins, §3.3.4).
        _ = Self.read(&cpu, &bus, 0x4000)
        bus.memory.writeLong(8, at: 0x4000)
        #expect(Self.read(&cpu, &bus, 0x4000, access: Consts.pageCacheDisable) == 7)

        // WT: the line comes in shared and every store also goes to memory.
        _ = Self.read(&cpu, &bus, 0x5000, access: Consts.pageWriteThrough)
        #expect(Self.state(cpu, 0x5000) == .shared)
        Self.write(&cpu, &bus, 0xCAFE_F00D, 0x5004, access: Consts.pageWriteThrough)
        #expect(bus.memory.longRead(at: 0x5004) == 0xCAFE_F00D && Self.read(&cpu, &bus, 0x5004) == 0xCAFE_F00D)
        #expect(Self.state(cpu, 0x5000) == .shared)
    }

    @Test func aFullSetReplacesAWayAndWritesBackItsModifiedLine() {
        var (cpu, bus) = Self.xp()
        let stride: UInt32 = 128 * 32                     // same set
        for k in 0..<4 as Range<UInt32> { _ = Self.read(&cpu, &bus, 0x2000 + k * stride) }
        let first = DataCache.set(0x2000) * DataCache.ways
        #expect((0..<4).map { cpu.dataCache!.lines.tags[first + $0] } == [0x2000, 0x3000, 0x4000, 0x5000])
        Self.write(&cpu, &bus, 0x0BAD_CAFE, 0x2000)
        _ = Self.read(&cpu, &bus, 0x2000 + 4 * stride)    // counter 0: way 0 goes, written back first
        #expect(bus.memory.longRead(at: 0x2000) == 0x0BAD_CAFE)
        #expect(cpu.dataCache!.lines.tags[first] == 0x6000 && Self.state(cpu, 0x2000) == .invalid)
        _ = Self.read(&cpu, &bus, 0x2000)                 // counter 1: way 1 goes
        #expect(cpu.dataCache!.lines.tags[first + 1] == 0x2000)
        // ITI zeroes the counter.
        cpu.storeControl(Asm.stc(0, .dirbase))            // r0: no ITI, counter kept
        cpu[r: 9] = Consts.dirbaseITI
        cpu.storeControl(Asm.stc(9, .dirbase))
        #expect(cpu.dataCache!.lines.counter == 0)
    }

    @Test func replacementControlPicksTheWayOrStopsFills() {
        var (cpu, bus) = Self.xp()
        cpu[.dirbase] = 2 << 10 | 2 << 8                  // RC 10, RB 2
        _ = Self.read(&cpu, &bus, 0x2000)
        #expect(cpu.dataCache!.lines.tags[DataCache.set(0x2000) * DataCache.ways + 2] == 0x2000)
        Self.write(&cpu, &bus, 99, 0x2000)
        DataCacheUnit.flush(&cpu, 0x2000 + 7 * 4096, memory: &bus)   // any address in the set: way RB
        #expect(bus.memory.longRead(at: 0x2000) == 99 && Self.state(cpu, 0x2000) == .invalid)
        cpu[.dirbase] = 3 << 10                           // RC 11: no fills
        _ = Self.read(&cpu, &bus, 0x7000)
        #expect(Self.state(cpu, 0x7000) == .invalid)
    }

    @Test func pfldAndLockedAccessesUseTheBusUnlessTheLineIsModified() {
        var (cpu, bus) = Self.xp()
        bus.memory.writeLong(1, at: 0x2000)
        _ = Self.read(&cpu, &bus, 0x2000)
        bus.memory.writeLong(2, at: 0x2000)
        #expect(Self.read(&cpu, &bus, 0x2000, pipelined: true) == 2)           // E hit: bus data
        #expect(Self.read(&cpu, &bus, 0x2000, access: DataCacheUnit.locked) == 2)
        Self.write(&cpu, &bus, 3, 0x2000)
        #expect(Self.read(&cpu, &bus, 0x2000, pipelined: true) == 3)           // M hit: cached data
        #expect(Self.read(&cpu, &bus, 0x2000, access: DataCacheUnit.locked) == 3)
        _ = Self.read(&cpu, &bus, 0x9000, pipelined: true)
        #expect(Self.state(cpu, 0x9000) == .invalid)                            // pfld never fills
        // A locked store goes to the bus and updates the hit line.
        Self.write(&cpu, &bus, 4, 0x2000, access: DataCacheUnit.locked)
        #expect(bus.memory.longRead(at: 0x2000) == 4 && Self.read(&cpu, &bus, 0x2000) == 4)
    }

    @Test func snoopingWritesBackAndShares() {
        var (cpu, bus) = Self.xp()
        _ = Self.read(&cpu, &bus, 0x2000)
        Self.write(&cpu, &bus, 5, 0x2010)
        DataCacheUnit.snoop(&cpu, 0x2010, invalidate: false, memory: &bus)
        #expect(bus.memory.longRead(at: 0x2010) == 5 && Self.state(cpu, 0x2000) == .shared)
        Self.write(&cpu, &bus, 6, 0x2010)                  // S: written through
        #expect(bus.memory.longRead(at: 0x2010) == 6)
        DataCacheUnit.snoop(&cpu, 0x2000, invalidate: true, memory: &bus)
        #expect(Self.state(cpu, 0x2000) == .invalid)
    }

    @Test func copiesKeepTheirOwnLines() {
        var (cpu, bus) = Self.xp()
        bus.memory.writeLong(2, at: 0x2000)
        _ = Self.read(&cpu, &bus, 0x2000)
        var copy = cpu
        Self.write(&copy, &bus, 77, 0x2000)
        #expect(Self.state(cpu, 0x2000) == .exclusive && Self.state(copy, 0x2000) == .modified)
        #expect(Self.read(&cpu, &bus, 0x2000) == 2)
    }

    /// ld.l, st.l, ld.l and flush as a program: the store stays in the cache until flush.
    @Test func aProgramSeesItsOwnStoresAndFlushPublishesThem() {
        // A cycle issues an aligned pair, so the flush starts a pair of its own.
        let program = Asm.li(0x2000, 2) + Asm.li(0x1234_5678, 4) + [
            Asm.ldl(0, 2, 3), Asm.stl(4, 0, 2), Asm.ldl(0, 2, 5), Asm.nop, Asm.imm(0x0D, 0, 2, 0), Asm.nop,
        ]
        var (cpu, bus) = Self.xp(program)
        bus.memory.writeLittleLong(0xFEED_0000, at: 0x2000)
        while cpu.executed < 8 { cpu.cycle(memory: &bus) }
        #expect(cpu[r: 3] == 0xFEED_0000 && cpu[r: 5] == 0x1234_5678)
        #expect(bus.memory.readLittleLong(at: 0x2000) == 0xFEED_0000)
        while cpu.executed < 10 { cpu.cycle(memory: &bus) }
        #expect(bus.memory.readLittleLong(at: 0x2000) == 0x1234_5678)
    }

}

/// Default construction must expose the same XP cache semantics as explicit selection.
@Suite struct DefaultDataCacheTests {
    typealias Cache = DataCacheTests

    static func processor(_ program: [UInt32] = []) -> (i860Xp, CachingBus) {
        let (cpu, bus) = machine(program)
        return (cpu, CachingBus(memory: bus))
    }

    @Test func withoutKENNothingIsCached() {
        var (cpu, bus) = machine([])
        bus.writeLong(1, at: 0x2000)
        #expect(DataPort.busRead(&cpu, 0x2000, size: 4, memory: &bus) == 1)
        bus.writeLong(2, at: 0x2000)
        #expect(DataPort.busRead(&cpu, 0x2000, size: 4, memory: &bus) == 2 && cpu.dataCache == nil)
    }

    @Test func fourWaysWriteBackAndTheCounterReplaces() {
        var (cpu, bus) = Self.processor()
        let stride: UInt32 = 128 * 32
        bus.memory.writeLong(1, at: 0x2000)
        #expect(Cache.read(&cpu, &bus, 0x2000) == 1 && cpu.dataCache!.ways == 4)
        Cache.write(&cpu, &bus, 9, 0x2000)
        for k: UInt32 in 1..<4 { _ = Cache.read(&cpu, &bus, 0x2000 + k * stride) }
        #expect(bus.memory.longRead(at: 0x2000) == 1 && Cache.state(cpu, 0x2000) == .modified)
        _ = Cache.read(&cpu, &bus, 0x6000)
        #expect(bus.memory.longRead(at: 0x2000) == 9 && Cache.state(cpu, 0x2000) == .invalid)
        _ = Cache.read(&cpu, &bus, 0x7000)
        let first = DataCache.set(0x2000) * DataCache.ways
        #expect((0..<4).map { cpu.dataCache!.lines.tags[first + $0] } == [0x6000, 0x7000, 0x4000, 0x5000])
    }

    @Test func cdPreventsFillsAndWTUsesSharedLines() {
        var (cpu, bus) = Self.processor()
        _ = Cache.read(&cpu, &bus, 0x3000, access: Consts.pageCacheDisable)
        #expect(Cache.state(cpu, 0x3000) == .invalid)
        _ = Cache.read(&cpu, &bus, 0x3000, access: Consts.pageWriteThrough)
        #expect(Cache.state(cpu, 0x3000) == .shared)
        Cache.write(&cpu, &bus, 7, 0x3000)
        #expect(bus.memory.longRead(at: 0x3000) == 7 && Cache.read(&cpu, &bus, 0x3000) == 7)
    }

    @Test func pfldAndLocksReadCleanLinesFromTheBus() {
        var (cpu, bus) = Self.processor()
        bus.memory.writeLong(1, at: 0x2000)
        _ = Cache.read(&cpu, &bus, 0x2000)
        bus.memory.writeLong(2, at: 0x2000)
        #expect(Cache.read(&cpu, &bus, 0x2000, pipelined: true) == 2)
        #expect(Cache.read(&cpu, &bus, 0x2000, access: DataCacheUnit.locked) == 2)
        Cache.write(&cpu, &bus, 3, 0x2000, access: DataCacheUnit.locked)
        #expect(bus.memory.longRead(at: 0x2000) == 3 && Cache.read(&cpu, &bus, 0x2000) == 3)
        _ = Cache.read(&cpu, &bus, 0x9000, pipelined: true)
        #expect(Cache.state(cpu, 0x9000) == .invalid)
    }

    @Test func flushUsesTagsUnlessReplacementControlSelectsAWay() {
        var (cpu, bus) = Self.processor()
        _ = Cache.read(&cpu, &bus, 0x2000)
        _ = Cache.read(&cpu, &bus, 0x3000)
        Cache.write(&cpu, &bus, 5, 0x3000)
        cpu[.dirbase] = 1 << 8                             // RC 00: tag, not RB
        DataCacheUnit.flush(&cpu, 0x7000, memory: &bus)
        #expect(Cache.state(cpu, 0x3000) == .modified)
        cpu[.dirbase] = 2 << 10 | 1 << 8                   // RC 10: RB selects way 1
        DataCacheUnit.flush(&cpu, 0x7000, memory: &bus)
        #expect(bus.memory.longRead(at: 0x3000) == 5)
        #expect(Cache.state(cpu, 0x3000) == .invalid && Cache.state(cpu, 0x2000) == .exclusive)
        cpu[.dirbase] = 2 << 10 | 3 << 8
        _ = Cache.read(&cpu, &bus, 0x4000)
        #expect(cpu.dataCache!.lines.tags[DataCache.set(0x2000) * DataCache.ways + 3] == 0x4000)
        cpu[.dirbase] = 3 << 10
        _ = Cache.read(&cpu, &bus, 0x6100)
        #expect(Cache.state(cpu, 0x6100) == .invalid)
    }

    @Test func aProgramsStoresWaitForFlush() {
        let program = Asm.li(0x2000, 2) + Asm.li(0x1234_5678, 4) + [
            Asm.ldl(0, 2, 3), Asm.stl(4, 0, 2), Asm.ldl(0, 2, 5), Asm.nop, Asm.imm(0x0D, 0, 2, 0), Asm.nop,
        ]
        var (cpu, bus) = Self.processor(program)
        bus.memory.writeLittleLong(0xFEED_0000, at: 0x2000)
        while cpu.executed < 8 { cpu.cycle(memory: &bus) }
        #expect(cpu[r: 3] == 0xFEED_0000 && cpu[r: 5] == 0x1234_5678)
        #expect(bus.memory.readLittleLong(at: 0x2000) == 0xFEED_0000)
        while cpu.executed < 10 { cpu.cycle(memory: &bus) }
        #expect(bus.memory.readLittleLong(at: 0x2000) == 0x1234_5678)
    }
}
