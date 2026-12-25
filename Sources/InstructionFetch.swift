// XP instruction fetch: a 128-set four-way virtually tagged cache of 32-byte lines,
// uncached pair assembly from the bus or the CS8 boot ROM, and the side-effect-limited
// debugger fetch.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 3: page 3-6 (instruction cache, ITI flush), page 3-7 (CS8 8-bit boot fetch).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 3  instructions are fetched in aligned 64-bit pairs, the unit dual mode executes.
//   page 3-7  with CS8 set, cache misses are 8-bit bus cycles (bootPair); CS8 is set by hardware
//             and cleared by software once.
//   §7.5      instruction protection is checked only on a fetch from memory (I-cache miss).
//   page 3-6  ITI empties the instruction cache.
// N11 rules, by section of data book 240874-001:
//   §3.2      a fetch from a page with CD set does not fill the N11 instruction cache.
//   Table 2.4 RC 01 fills way RB; §3.2.3 otherwise first invalid way, then a counter.
//   Table 2.11  the instruction cache is 16 KB (WideFetchCache: 128 sets of four 32-byte lines).
// Board-adapter convention: outside CS8 the instruction at an 8-aligned address is the bus
// long four bytes above it; in CS8 boot byte k occupies bits 8k..8k+7 of the pair.
// Intel hardware manual 240330-002 §3.3.5, p. 3-19 establishes byte fetches on D7..D0,
// not the complete NeXTdimension mapping. MacXT CLEANROOM_II.md §4.13 is a compatibility
// description, not independent wiring evidence. See Documentation/Independent-evidence-review.md.

@usableFromInline enum Fetcher {

    @inlinable @inline(__always) static func granule(_ address: UInt32) -> UInt32 { address & ~7 }

    // MARK: cached path

    /// XP instruction-cache lookup; hits do not change replacement order.
    @inlinable @inline(__always) static func cachedLine(_ cpu: inout i860Xp, at address: UInt32) -> FetchedPair? {
        cpu.wideCache?.lookup(address)
    }

    @inlinable @inline(__always) static func pair<Bus: i860XpBus>(_ cpu: inout i860Xp, at address: UInt32,
                                                                memory: inout Bus) -> UInt64? {
        if let line = cachedLine(&cpu, at: address) { return line.pair }
        return fill(&cpu, at: address, memory: &memory)
    }

    /// A miss fetches the whole 32-byte line, unless the page disables caching (§3.2).
    @inlinable static func fill<Bus: i860XpBus>(_ cpu: inout i860Xp, at address: UInt32, memory: inout Bus) -> UInt64? {
        guard let physical = physicalAddress(&cpu, of: address, memory: &memory) else { return nil }
        let wanted = readPair(&cpu, at: physical, memory: &memory)
        if cpu.c[.dirbase] & Consts.dirbaseATE != 0,
           (PageTranslator.cachedTranslation(&cpu, address >> 12)?.flags ?? 0) & Consts.pageCacheDisable != 0 { return wanted }
        let (line, source) = (WideFetchCache.lineAddress(address), WideFetchCache.lineAddress(physical))
        func quarter(_ index: UInt32) -> FetchedPair {
            let bits = source &+ index * 8 == physical ? wanted : readPair(&cpu, at: source &+ index * 8, memory: &memory)
            return FetchedPair(pair: bits, address: line &+ index * 8)
        }
        let quarters = (quarter(0), quarter(1), quarter(2), quarter(3))
        if cpu.wideCache == nil { cpu.wideCache = WideFetchCache() }
        // RC 01: cache testing replaces way RB.
        let way: Int? = cpu.c[.dirbase] >> 10 & 3 == 1 ? Int(cpu.c[.dirbase] >> 8 & 3) : nil
        cpu.wideCache!.insert(quarters, address: address, physical: physical, way: way)
        return wanted
    }

    @inlinable static func fetchWord<Bus: i860XpBus>(_ cpu: inout i860Xp, at address: UInt32,
                                              memory: inout Bus) -> UInt32? {
        guard let both = pair(&cpu, at: address, memory: &memory) else { return nil }
        let upperHalf = address & 4 != 0
        return UInt32(truncatingIfNeeded: upperHalf ? both >> 32 : both)
    }

    // MARK: uncached path

    /// The bus address of the pair holding `address`; nil for an access fault, which the
    /// sequencer turns into the IAT trap.
    @inlinable static func physicalAddress<Bus: i860XpBus>(_ cpu: inout i860Xp, of address: UInt32, memory: inout Bus) -> UInt32? {
        guard cpu.c[.dirbase] & Consts.dirbaseATE != 0 else { return granule(address) }
        let key = PageTranslator.pageKey(&cpu, address)
        if cpu.fetchPageMemo.key == key { return cpu.fetchPageMemo.frame | granule(address) & 0xFFF }
        guard let translated = PageTranslator.mapAddress(&cpu, address, write: false, memory: &memory) else { return nil }
        cpu.fetchPageMemo = PageMemo(key: key, frame: translated & 0xFFFF_F000)
        return granule(translated)
    }

    /// Reads the pair at an aligned bus address.
    @inlinable static func readPair<Bus: i860XpBus>(_ cpu: inout i860Xp, at physical: UInt32, memory: inout Bus) -> UInt64 {
        guard cpu.c[.dirbase] & Consts.dirbaseCS8 == 0 else {
            return bootPair(&cpu, at: physical, memory: &memory)
        }
        // Adapter longs are complete values. Keep their access order (upper, then lower)
        // while placing them in the instruction packet's little-endian byte representation.
        var packet: UInt64 = 0
        withUnsafeMutableBytes(of: &packet) { bytes in
            bytes.storeBytes(of: memory.longRead(at: physical).littleEndian, toByteOffset: 4, as: UInt32.self)
            bytes.storeBytes(of: memory.longRead(at: physical &+ 4).littleEndian, toByteOffset: 0, as: UInt32.self)
        }
        return UInt64(littleEndian: packet)
    }

    /// CS8 serial transport: one byte per address, stored in packet order before decoding.
    /// The adapter mapping is retained as compatibility policy, not newly proven wiring.
    @inlinable static func bootPair<Bus: i860XpBus>(_ cpu: inout i860Xp, at physical: UInt32, memory: inout Bus) -> UInt64 {
        var packet: UInt64 = 0
        withUnsafeMutableBytes(of: &packet) { bytes in
            for lane in bytes.indices {
                bytes[lane] = memory.readBootByte(at: physical &+ UInt32(lane))
            }
        }
        return UInt64(littleEndian: packet)
    }

    // MARK: debugger

    /// Looks at memory as the processor would. A fault is only an answer here, never a trap.
    static func instruction<Bus: i860XpBus>(_ cpu: inout i860Xp, at address: UInt32, memory: inout Bus) -> UInt32? {
        fetchWord(&cpu, at: address, memory: &memory)
    }
}
