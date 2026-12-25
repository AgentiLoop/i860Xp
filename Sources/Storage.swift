// Inline storage: fixed-width rows nested into power-of-two tables addressed by masked
// byte offset, the six-slot control-register block (6 and 7 read zero), and the pairCache line.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   none: host-side storage layout (Documentation/Bus-and-storage.md).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   The only manual content here: control registers numbered fir 0, psr 1, dirbase 2, db 3,
//   fsr 4, epsr 5, as ld.c/st.c encode them (6 and 7 name nothing on the N10); and the
//   instruction-cache line, which ITI empties (page 3-6). The rest is Swift storage.
// See Documentation/Bus-and-storage.md.

import Darwin

/// A row of identical values held as one homogeneous tuple, so the row is contiguous memory
/// living inside whatever contains it — no heap, no reference.
@usableFromInline struct X4<Element: Sendable>: Sendable {
    @usableFromInline var cells: (Element, Element, Element, Element)

    @inlinable init(repeating fill: Element) { cells = (fill, fill, fill, fill) }
}

/// The eight-wide version of the same idea.
@usableFromInline struct X8<Element: Sendable>: Sendable {
    @usableFromInline var cells: (Element, Element, Element, Element, Element, Element, Element, Element)

    @inlinable init(repeating fill: Element) { cells = (fill, fill, fill, fill, fill, fill, fill, fill) }
}

/// A flat view of `Storage` (rows nested inside rows) as `Element`s. The element count is
/// whatever fits — a power of two — and every index wraps by masking.
@usableFromInline struct Bank<Storage: Sendable, Element>: Sendable {
    @usableFromInline var backing: Storage

    @inlinable init(_ backing: Storage) { self.backing = backing }

    /// Element count minus one; doubles as the index wrap mask.
    @inlinable @inline(__always) static var indexMask: Int {
        MemoryLayout<Storage>.stride / MemoryLayout<Element>.stride &- 1
    }

    @inlinable @inline(__always) static func offset(_ index: Int) -> Int {
        (index & indexMask) &* MemoryLayout<Element>.stride
    }

    /// Both directions work on the storage where it sits, hence the mutating read.
    @inlinable subscript(index: Int) -> Element {
        @inline(__always) mutating get {
            withUnsafeMutablePointer(to: &backing) {
                UnsafeRawPointer($0).load(fromByteOffset: Self.offset(index), as: Element.self)
            }
        }
        @inline(__always) set {
            withUnsafeMutablePointer(to: &backing) {
                UnsafeMutableRawPointer($0).storeBytes(of: newValue, toByteOffset: Self.offset(index), as: Element.self)
            }
        }
    }

    /// Read-only access for callers holding an immutable table.
    @inlinable func peek(_ index: Int) -> Element {
        withUnsafeBytes(of: backing) { $0.load(fromByteOffset: Self.offset(index), as: Element.self) }
    }

    /// Byte-for-byte equality of the whole table.
    @inlinable func sameBits(as other: Self) -> Bool {
        withUnsafeBytes(of: backing) { lhs in
            withUnsafeBytes(of: other.backing) { rhs in
                guard let left = lhs.baseAddress, let right = rhs.baseAddress else { return true }
                return memcmp(left, right, lhs.count) == 0
            }
        }
    }
}

/// Every control register in one vector lane each, indexed as ld.c/st.c number them: the six
/// both models have (0-5) and the N11's bear, ccr, p0-p3 (6-11). Which numbers a model can
/// reach is ld.c/st.c's business (ControlRegisterOps.selector); here 12-15 read 0 and ignore writes.
@usableFromInline struct ControlFile: Sendable, Equatable {
    @usableFromInline var lanes = SIMD16<UInt32>()   // lanes 0-11 used, 12-15 always zero

    @inlinable init() { }

    @inlinable subscript(index: Int) -> UInt32 {
        @inline(__always) get { (0..<12).contains(index) ? lanes[index] : 0 }
        @inline(__always) set { if (0..<12).contains(index) { lanes[index] = newValue } }
    }

    // Read through the stored file, not through i860Xp's computed members: in a debug build a
    // computed member of i860Xp called on an inout processor copies the whole processor first.
    @inlinable subscript(register: i860Xp.ControlRegister) -> UInt32 {
        @inline(__always) get { self[register.rawValue] }
        @inline(__always) set { self[register.rawValue] = newValue }
    }

    @inlinable @inline(__always) func psr(_ bit: UInt32) -> Bool { lanes[1] & bit != 0 }
    @inlinable @inline(__always) var activeRounding: UInt32 { lanes[4] >> 2 & 3 }
    @inlinable @inline(__always) var resultTrapsOn: Bool { lanes[4] & Consts.fsrFTE != 0 }
    @inlinable @inline(__always) var bigEndian: Bool { lanes[5] & Consts.epsrBE != 0 }
}

/// One cached instruction pair, a quarter of an instruction-cache line: the aligned 64 bits and
/// the virtual address they were fetched for.
///
/// `lane` is worked out once, when the line is filled, and rides in what would otherwise be
/// padding. Per word (low word in the even bit, high word in the odd one): bits 0/1 it may run
/// in the quiet lane, bits 2/3 it needs every end-of-cycle chore, bits 4/5 it needs the INT pin
/// and the host's attention flag looked at again.
@usableFromInline struct FetchedPair: Sendable {
    @usableFromInline var address: UInt32, lane: UInt8
    /// Native traces (TraceCompiler.swift), in what would be padding: the registry number of
    /// the trace last found at this line's entry (bit 15 set for the odd word), 0 for none.
    /// Lane bits 6/7 mark an even/odd entry where no trace can be compiled. A refill starts clean.
    @usableFromInline var trace: UInt16
    @usableFromInline var pair: UInt64

    @inlinable init(pair words: UInt64, address tag: UInt32) {
        address = tag
        trace = 0
        pair = words
        lane = QuietLane.classify(UInt32(truncatingIfNeeded: words))
            | QuietLane.classify(UInt32(truncatingIfNeeded: words >> 32)) << 1
    }
}

/// Which primary opcodes the quiet lane may issue without the per-word dual/KNF checks.
@usableFromInline enum QuietLane {
    /// Register-only core work: add/sub/shift (not bla) and the three real logical forms.
    @inlinable static var registerOnly: UInt64 { 0xBBBB_0000_0000_0000 | 0x0000_DFFF_0000_0000 }
    /// Integer ld/st (they reach the bus) and the branches with no delay slot (bte/btne, bc/bnc).
    @inlinable static var busOrNear: UInt64 { 0x5000_0000 | 0x00F0_0000 | 0xBB }
    /// br/call, bc.t/bnc.t and bla: their delay slot may hold anything.
    @inlinable static var delayed: UInt64 { 0x0000_2000_0000_0000 | 0xAC00_0000 }

    @inlinable static func classify(_ word: UInt32) -> UInt8 {
        // An FP-escape word without the D bit touches only registers and the FP pipes: in a quiet
        // processor it neither asks for dual mode nor meets KNF, and a trap it raises is handled
        // by the lane like any other.
        if word >> 26 == 0x12 { return word & Consts.dualBit == 0 ? 0x01 : 0 }
        let bit = UInt64(1) << (word >> 26)
        if registerOnly & bit != 0 { return 0x01 }
        if busOrNear & bit != 0 { return 0x11 }
        if delayed & bit != 0 { return 0x15 }
        return 0
    }
}

/// The i860 XP's 16 KB instruction cache (data book 240874-001 §3.2.2, Figure 3.5): 128 sets of
/// four 32-byte lines, each with a virtual and a physical tag and one validity bit for both. A
/// miss fills a whole line. It takes the way already holding the same physical line, which is
/// never entered twice; else the first invalid way (0..3); else the way a counter names (§3.2.3).
/// Under dirbase RC 01 it takes way RB (Table 2.4). The chip's counter is not specified; this one
/// counts to four. RESET and ITI drop the cache and so zero it. The lines are on the heap and
/// copied only when a shared copy is written.
@usableFromInline struct WideFetchCache: Sendable {
    @usableFromInline static let sets = 128, ways = 4, pairsPerLine = 4
    @usableFromInline static let lineCount = sets * ways

    /// Four instruction pairs, lowest address first.
    @usableFromInline typealias Line = (FetchedPair, FetchedPair, FetchedPair, FetchedPair)

    /// Fixed-size heap tables behind `let` pointers: a class's `var` array costs a dynamic
    /// exclusivity check on every access, and the cache is looked up once per fetched pair.
    @usableFromInline final class Lines: @unchecked Sendable {
        /// Per line, the virtual line address with the validity bit in bit 0.
        @usableFromInline let tags: UnsafeMutablePointer<UInt32>
        /// Per line, the bus address it was fetched from.
        @usableFromInline let physical: UnsafeMutablePointer<UInt32>
        @usableFromInline let pairs: UnsafeMutablePointer<FetchedPair>
        @usableFromInline var counter = 0

        @inlinable init() {
            tags = .allocate(capacity: WideFetchCache.lineCount)
            tags.initialize(repeating: 0, count: WideFetchCache.lineCount)
            physical = .allocate(capacity: WideFetchCache.lineCount)
            physical.initialize(repeating: 0, count: WideFetchCache.lineCount)
            pairs = .allocate(capacity: WideFetchCache.lineCount * WideFetchCache.pairsPerLine)
            pairs.initialize(repeating: FetchedPair(pair: 0, address: 0), count: WideFetchCache.lineCount * WideFetchCache.pairsPerLine)
        }

        deinit {
            tags.deallocate()
            physical.deallocate()
            pairs.deallocate()
        }

        @inlinable func copy() -> Lines {
            let twin = Lines()
            twin.tags.update(from: tags, count: WideFetchCache.lineCount)
            twin.physical.update(from: physical, count: WideFetchCache.lineCount)
            twin.pairs.update(from: pairs, count: WideFetchCache.lineCount * WideFetchCache.pairsPerLine)
            twin.counter = counter
            return twin
        }
    }

    @usableFromInline var storage = Lines()

    @inlinable init() {}

    @inlinable @inline(__always) static func lineAddress(_ address: UInt32) -> UInt32 { address & ~31 }

    /// The first of the four lines an address may be in (address bits 11..5 select the set).
    @inlinable @inline(__always) static func firstLine(for address: UInt32) -> Int {
        Int(truncatingIfNeeded: address >> 5 & UInt32(sets - 1)) * ways
    }

    /// Where the pair holding `address` is, if its line is cached.
    @inlinable @inline(__always) func slot(of address: UInt32) -> Int? {
        let first = Self.firstLine(for: address), valid = Self.lineAddress(address) | 1
        for line in first..<first + Self.ways where storage.tags[line] == valid {
            return line * Self.pairsPerLine + Int(truncatingIfNeeded: address >> 3 & 3)
        }
        return nil
    }

    @inlinable @inline(__always) mutating func unique() {
        if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
    }

    /// The cached pair holding `address`. A hit leaves the set as it is.
    @inlinable @inline(__always) func lookup(_ address: UInt32) -> FetchedPair? {
        let first = Self.firstLine(for: address), valid = Self.lineAddress(address) | 1
        let lines = storage
        let tags = lines.tags + first
        var way = 0
        if tags[0] != valid {
            if tags[1] == valid { way = 1 } else if tags[2] == valid { way = 2 } else if tags[3] == valid { way = 3 } else { return nil }
        }
        return lines.pairs[(first + way) * Self.pairsPerLine + Int(truncatingIfNeeded: address >> 3 & 3)]
    }

    /// Changes the cached pair holding `address`, if present (trace annotations only).
    @inlinable mutating func annotate(_ address: UInt32, _ change: (inout FetchedPair) -> Void) {
        guard let slot = slot(of: address) else { return }
        unique()
        change(&storage.pairs[slot])
    }

    /// Enters the line fetched for `address` from bus address `physical`; `chosen` is way RB.
    @inlinable mutating func insert(_ line: Line, address: UInt32, physical: UInt32, way chosen: Int? = nil) {
        let first = Self.firstLine(for: address), source = Self.lineAddress(physical)
        unique()
        let way: Int
        if let same = (0..<Self.ways).first(where: { storage.tags[first + $0] != 0 && storage.physical[first + $0] == source }) {
            way = same
        } else if let chosen {
            way = chosen
        } else if let invalid = (0..<Self.ways).first(where: { storage.tags[first + $0] == 0 }) {
            way = invalid
        } else {
            way = storage.counter
            storage.counter = (storage.counter + 1) % Self.ways
        }
        storage.tags[first + way] = Self.lineAddress(address) | 1
        storage.physical[first + way] = source
        let pairs = storage.pairs + (first + way) * Self.pairsPerLine
        (pairs[0], pairs[1], pairs[2], pairs[3]) = line
    }

    /// An inquiry for the line at bus address `address`: whether it is cached, and with
    /// `invalidate` it leaves. The set index lies inside the page offset, so a physical address
    /// selects the same set as its virtual one.
    @inlinable mutating func snoop(_ address: UInt32, invalidate: Bool) -> Bool {
        let first = Self.firstLine(for: address), source = Self.lineAddress(address)
        guard let line = (first..<first + Self.ways).first(where: { storage.tags[$0] != 0 && storage.physical[$0] == source })
        else { return false }
        if invalidate {
            unique()
            storage.tags[line] = 0
        }
        return true
    }
}
