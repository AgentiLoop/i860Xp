// The i860 XP's 16 KB data cache: four ways of 128 sets of 32-byte lines, MESI.
// Written from Intel i860 XP (N11) Microprocessor Data Book, 240874-001, May 1991.
//
// N11 rules, by section of data book 240874-001:
//   §3.2      16 KB; a line is filled only on a read miss that software (PTE CD clear) and hardware
//             (KEN#, `i860XpBus.cacheable(at:)`) agree is cacheable; a store miss goes to the bus and
//             allocates nothing.
//   §3.2.1    the cache holds data in memory order, BE has no influence (so it sits at the bus
//             address, after the byte-order lanes).
//   §3.2.1.1, Table 3.2  read fill: E, or S when the page is write-through (WT makes the processor
//             ignore WB/WT#; the pin itself is taken as always high). Write hit: E -> M with no bus
//             cycle, M stays, S writes through and stays S. Write-back happens on replacement or flush.
//   §3.2.3    replacement: the first invalid way (0..3), else a pseudorandom counter; RESET and ITI
//             zero the counters.
//   Table 2.4 RC 01/10 replace the way RB names; RC 11 disables replacement (taken here as no fills).
//   §3.2.4.3  locked loads use the bus data unless the line is modified; locked stores go to the bus
//             and update a hit line.
//   §2.6.1.5, §3.3.5  pfld always uses the bus and never fills, except that a hit on a modified
//             line supplies the cached data.
//   §3.3.4    cache state wins over page attributes: a hit is served whatever CD says, and a store to
//             a WT page hitting an E or M line only updates the cache.
//   §10 flush "write back (if modified) the line in data cache that has address (#const + isrc2) and
//             invalidate its virtual and physical tags"; with RC 01/10 the way is RB (§3.2.2).
//   §3.3.3    a paging-unit write (setting A) is snooped by the data cache for invalidation.
//   §3.3      ITI invalidates only the virtual tags, which a physically tagged model does not keep.
// Departures: no virtual tags (they only speed lookup and are re-made from the physical tag on a
// hit); the pseudorandom counter is this package's: a two-bit count that advances on each
// replacement of a valid line. Boards snoop through `i860Xp.snoop` (Snooping.swift).

/// The lines, their tags and states, held on the heap and copied only when a shared copy is
/// written, so a processor that never fills a line pays nothing.
@usableFromInline struct DataCache: Sendable {
    @usableFromInline static let sets = 128, ways = 4, longsPerLine = 8

    @usableFromInline enum State: UInt8 { case invalid = 0, shared, exclusive, modified }

    /// Fixed-size heap tables behind `let` pointers: a class's `var` array costs a dynamic
    /// exclusivity check on every access, and every load and store looks a line up.
    @usableFromInline final class Lines: @unchecked Sendable {
        @usableFromInline static let slots = DataCache.sets * DataCache.ways
        @usableFromInline static let longs = slots * DataCache.longsPerLine
        /// Line base (bus address), `.max` when invalid; index set * ways + way.
        @usableFromInline let tags: UnsafeMutablePointer<UInt32>
        @usableFromInline let states: UnsafeMutablePointer<State>
        /// Eight bus longs per line; the first byte of a long is its most significant.
        @usableFromInline let data: UnsafeMutablePointer<UInt32>
        @usableFromInline var counter = 0

        @inlinable init() {
            tags = .allocate(capacity: Self.slots)
            tags.initialize(repeating: .max, count: Self.slots)
            states = .allocate(capacity: Self.slots)
            states.initialize(repeating: .invalid, count: Self.slots)
            data = .allocate(capacity: Self.longs)
            data.initialize(repeating: 0, count: Self.longs)
        }

        deinit {
            tags.deallocate()
            states.deallocate()
            data.deallocate()
        }

        @inlinable func copy() -> Lines {
            let twin = Lines()
            twin.tags.update(from: tags, count: Self.slots)
            twin.states.update(from: states, count: Self.slots)
            twin.data.update(from: data, count: Self.longs)
            twin.counter = counter
            return twin
        }
    }

    @usableFromInline var lines = Lines()
    /// The XP always uses all four ways (16 KB).
    @inlinable var ways: Int { Self.ways }

    @inlinable init() {}

    @inlinable static func base(_ address: UInt32) -> UInt32 { address & ~31 }
    @inlinable static func set(_ address: UInt32) -> Int { Int(truncatingIfNeeded: address >> 5) & (sets - 1) }

    @inlinable mutating func unique() {
        if !isKnownUniquelyReferenced(&lines) { lines = lines.copy() }
    }

    /// The slot (set * ways + way) holding `address`'s line, if any.
    @inlinable func slot(of address: UInt32) -> Int? {
        let first = Self.set(address) * Self.ways, tag = Self.base(address)
        return (first..<first + ways).first { lines.tags[$0] == tag }
    }

    /// The bus long of a cached line at `address` (any byte within it).
    @inlinable func long(_ slot: Int, _ address: UInt32) -> UInt32 {
        lines.data[slot * Self.longsPerLine + Int(address >> 2 & 7)]
    }
}

@usableFromInline enum DataCacheUnit {
    /// `i860Xp.dataAccess` bit for an access made inside a lock sequence.
    @usableFromInline static let locked: UInt32 = 1 << 31

    // MARK: sizes within a bus long

    /// The `size`-byte datum at `address` out of the bus long holding it.
    @inlinable static func extract(_ long: UInt32, _ address: UInt32, size: Int) -> UInt32 {
        switch size {
        case 1: return long >> ((3 - (address & 3)) * 8) & 0xFF
        case 2: return long >> ((2 - (address & 2)) * 8) & 0xFFFF
        default: return long
        }
    }

    @inlinable static func insert(_ value: UInt32, into long: UInt32, _ address: UInt32, size: Int) -> UInt32 {
        switch size {
        case 1:
            let shift = (3 - (address & 3)) * 8
            return long & ~(0xFF << shift) | (value & 0xFF) << shift
        case 2:
            let shift = (2 - (address & 2)) * 8
            return long & ~(0xFFFF << shift) | (value & 0xFFFF) << shift
        default: return value
        }
    }

    @inlinable static func busRead<Bus: i860XpBus>(_ address: UInt32, size: Int, memory: inout Bus) -> UInt32 {
        switch size {
        case 1: UInt32(memory.readByte(at: address))
        case 2: UInt32(memory.readWord(at: address))
        default: memory.longRead(at: address)
        }
    }

    @inlinable static func busWrite<Bus: i860XpBus>(_ value: UInt32, _ address: UInt32, size: Int, memory: inout Bus) {
        switch size {
        case 1: memory.writeByte(UInt8(truncatingIfNeeded: value), at: address)
        case 2: memory.writeWord(UInt16(truncatingIfNeeded: value), at: address)
        default: memory.writeLong(value, at: address)
        }
    }

    // MARK: loads and stores (at bus addresses)

    /// A data read of 1, 2 or 4 bytes. `pipelined` is pfld.
    @inlinable static func read<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, size: Int, pipelined: Bool = false,
                                              memory: inout Bus) -> UInt32 {
        let inLock = cpu.dataAccess & locked != 0
        if let cache = cpu.dataCache, let slot = cache.slot(of: address) {
            // XP pfld and locked loads take bus data unless the line is modified.
            if !(pipelined || inLock) || cache.lines.states[slot] == .modified {
                return extract(cache.long(slot, address), address, size: size)
            }
            return busRead(address, size: size, memory: &memory)
        }
        if !pipelined, let slot = fill(&cpu, address, memory: &memory) {
            return extract(cpu.dataCache!.long(slot, address), address, size: size)
        }
        return busRead(address, size: size, memory: &memory)
    }

    /// A data write of 1, 2 or 4 bytes.
    @inlinable static func write<Bus: i860XpBus>(_ cpu: inout i860Xp, _ value: UInt32, _ address: UInt32, size: Int,
                                               memory: inout Bus) {
        guard cpu.dataCache != nil, let slot = cpu.dataCache!.slot(of: address) else {
            return busWrite(value, address, size: size, memory: &memory)
        }
        cpu.dataCache!.unique()
        let lines = cpu.dataCache!.lines
        let index = slot * DataCache.longsPerLine + Int(address >> 2 & 7)
        lines.data[index] = insert(value, into: lines.data[index], address, size: size)
        switch lines.states[slot] {
        case .shared: busWrite(value, address, size: size, memory: &memory)
        case .exclusive:
            lines.states[slot] = .modified
            if cpu.dataAccess & locked != 0 { busWrite(value, address, size: size, memory: &memory) }
        default:
            if cpu.dataAccess & locked != 0 { busWrite(value, address, size: size, memory: &memory) }
        }
    }

    // MARK: fills, replacement and write-back

    /// Brings `address`'s line in when the page, KEN# and RC allow; the slot it went to.
    @inlinable static func fill<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) -> Int? {
        let control = cpu.c[.dirbase] >> 10 & 3
        guard cpu.dataAccess & Consts.pageCacheDisable == 0, control != 3 else { return nil }
        let base = DataCache.base(address)
        guard memory.cacheable(at: base) else { return nil }
        if cpu.dataCache == nil { cpu.dataCache = DataCache() }
        cpu.dataCache!.unique()
        let lines = cpu.dataCache!.lines
        let ways = DataCache.ways
        let first = DataCache.set(address) * ways
        let way: Int
        if control != 0 {
            way = Int(cpu.c[.dirbase] >> 8) & (ways - 1)
        } else if let empty = (0..<ways).first(where: { lines.states[first + $0] == .invalid }) {
            way = empty
        } else {
            way = lines.counter
            lines.counter = (lines.counter + 1) & (ways - 1)
        }
        let slot = first + way
        writeBack(lines, slot, memory: &memory)
        for k in 0..<DataCache.longsPerLine {
            lines.data[slot * DataCache.longsPerLine + k] = memory.longRead(at: base &+ UInt32(k) * 4)
        }
        lines.tags[slot] = base
        lines.states[slot] = cpu.dataAccess & Consts.pageWriteThrough != 0 ? .shared : .exclusive
        return slot
    }

    /// A modified line goes back to memory at its physical tag; the line stays as it is.
    @inlinable static func writeBack<Bus: i860XpBus>(_ lines: DataCache.Lines, _ slot: Int, memory: inout Bus) {
        guard lines.states[slot] == .modified else { return }
        let base = lines.tags[slot]
        for k in 0..<DataCache.longsPerLine {
            memory.writeLong(lines.data[slot * DataCache.longsPerLine + k], at: base &+ UInt32(k) * 4)
        }
        lines.states[slot] = .exclusive
    }

    /// Writes back (if modified) and invalidates one slot.
    @inlinable static func evict<Bus: i860XpBus>(_ cpu: inout i860Xp, _ slot: Int, memory: inout Bus) {
        cpu.dataCache!.unique()
        let lines = cpu.dataCache!.lines
        writeBack(lines, slot, memory: &memory)
        lines.tags[slot] = .max
        lines.states[slot] = .invalid
    }

    // MARK: flush and snooping

    /// flush: with RC 01 or 10 the way RB of the set `address` selects; otherwise the line that
    /// holds `address` (translated through the TLB when paging is on), if any. Written back if
    /// modified, then invalidated.
    @inlinable static func flush<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, memory: inout Bus) {
        guard cpu.dataCache != nil else { return }
        let control = cpu.c[.dirbase] >> 10 & 3
        if control == 1 || control == 2 {
            return evict(&cpu, DataCache.set(address) * DataCache.ways + Int(cpu.c[.dirbase] >> 8 & 3), memory: &memory)
        }
        var physical = address
        if cpu.c[.dirbase] & Consts.dirbaseATE != 0 {
            guard let entry = PageTranslator.cachedTranslation(&cpu, address >> 12) else { return }
            physical = entry.frame & 0xFFFF_F000 | address & 0xFFF
        }
        if let slot = cpu.dataCache!.slot(of: physical) { evict(&cpu, slot, memory: &memory) }
    }

    /// An inquiry for the line holding bus address `address`: a modified line is written back,
    /// and with `invalidate` the line leaves (Table 3.3); without, it stays as S. The state the
    /// line had, if it was cached.
    @discardableResult
    @inlinable static func snoop<Bus: i860XpBus>(_ cpu: inout i860Xp, _ address: UInt32, invalidate: Bool,
                                               memory: inout Bus) -> DataCache.State? {
        guard cpu.dataCache != nil, let slot = cpu.dataCache!.slot(of: address) else { return nil }
        let before = cpu.dataCache!.lines.states[slot]
        if invalidate {
            evict(&cpu, slot, memory: &memory)
            return before
        }
        cpu.dataCache!.unique()
        let lines = cpu.dataCache!.lines
        writeBack(lines, slot, memory: &memory)
        lines.states[slot] = .shared
        return before
    }

    /// ITI zeroes the replacement counter.
    @inlinable static func resetReplacement(_ cpu: inout i860Xp) {
        guard cpu.dataCache != nil else { return }
        cpu.dataCache!.unique()
        cpu.dataCache!.lines.counter = 0
    }
}
