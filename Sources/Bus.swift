// Host bus contract for the i860 core: board-order byte/word/long access, boot-ROM
// bytes, the INT pin and the host attention flag.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   page 3-5 (byte order and the INT input pin), page 3-7 (CS8 boot-ROM fetch), section 7.7
//   (interrupt trap). The protocol itself is this package's design
//   (Documentation/Bus-and-storage.md).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   page 3-5  BE: the core complements the low address bits before calling the bus.
//   page 3-7  CS8: instruction-cache misses are 8-bit bus cycles, hence readBootByte.
//   page 3-5, §7.7  INT is the INT pin; it becomes the interrupt trap while IM is set.
//   §7.6      no data-access fault cause is a bus error: N10 accesses cannot fail.
// N11 rules: §2.8.6, §2.8.7, §4.2.5 bus and parity errors trap after the cycle (takeBusFault).
// N11 rules, by section of data book 240874-001:
//   §10      ldio, stio, ldint and scyc bus cycles.
//   §3.2      KEN# (cacheable): hardware's say in whether a line may be cached.
// The protocol itself and needsAttention are this package's design. See Documentation/Bus-and-storage.md.
// Not from the manual: that the bus is most-significant-byte-first is the NeXTdimension's memory
// as its 68k host sees it; what the core asks of such a bus for each of the processor's own
// addresses is the board's lane wiring (MacXT's NeXTdimension specification,
// Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md, section 4.13).

/// What a host board offers the processor. Every address is a board (MSB-first) address;
/// the core applies its own byte-order lanes before it gets here. Nothing can fail: a
/// read of nothing yields zero and a write to nothing vanishes.
public protocol i860XpBus {
    // MARK: data reads, most significant byte at `address`
    mutating func readByte(at address: UInt32) -> UInt8
    mutating func readWord(at address: UInt32) -> UInt16
    mutating func longRead(at address: UInt32) -> UInt32

    // MARK: data writes, most significant byte at `address`
    mutating func writeByte(_ value: UInt8, at address: UInt32)
    mutating func writeWord(_ value: UInt16, at address: UInt32)
    mutating func writeLong(_ value: UInt32, at address: UInt32)

    // MARK: boot path
    /// A single byte of boot ROM; all instruction fetches go through here while CS8 is on.
    mutating func readBootByte(at address: UInt32) -> UInt8

    // MARK: signals
    /// Current level of the INT input pin.
    var interruptRequest: Bool { get }
    /// When true, `run` stops after the cycle in progress so the host can act.
    var needsAttention: Bool { get }

    // MARK: i860 XP (N11) bus cycles (ldio, stio, ldint, scyc); never used by the N10
    /// An I/O-space read of `size` bytes (1, 2 or 4), value right-aligned.
    mutating func readIO(at address: UInt32, size: Int) -> UInt32
    /// An I/O-space write of the low `size` bytes of `value`.
    mutating func writeIO(_ value: UInt32, at address: UInt32, size: Int)
    /// An interrupt-acknowledge cycle; returns the vector the system supplies.
    mutating func interruptAcknowledge(at address: UInt32, size: Int) -> UInt32
    /// A special bus cycle (scyc); what it means is up to the board.
    mutating func specialCycle(at address: UInt32, size: Int)
    /// KEN#: whether the line at this bus address may enter the N11's data cache. A board that
    /// says yes must keep the cache coherent with other masters (snooping).
    mutating func cacheable(at address: UInt32) -> Bool
    /// N11: a bus error (BERR) or a read parity error (PEN# active, bad parity) raised since
    /// the last call, with the bus address of the erring cycle; each is reported once. Asked
    /// at the end of every cycle that may have touched the bus.
    mutating func takeBusFault() -> i860XpBusFault?
}

/// A failed bus cycle, as the N11 sees it (data book 240874-001, §2.8.6, §2.8.7, §4.2.5).
public struct i860XpBusFault: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case bus, parity }
    public var kind: Kind
    /// The bus address of the cycle; bear keeps bits 31..3.
    public var address: UInt32

    public init(_ kind: Kind, at address: UInt32) { (self.kind, self.address) = (kind, address) }
}

/// Quiet defaults: the pin is low, the host never asks for attention, and the N11's I/O
/// space is empty (reads give zero, writes and special cycles vanish).
extension i860XpBus {
    @inlinable public var interruptRequest: Bool { Self.idleSignal }
    @inlinable public var needsAttention: Bool { Self.idleSignal }
    @inlinable static var idleSignal: Bool { false }

    @inlinable public mutating func readIO(at address: UInt32, size: Int) -> UInt32 { 0 }
    @inlinable public mutating func writeIO(_ value: UInt32, at address: UInt32, size: Int) {}
    @inlinable public mutating func interruptAcknowledge(at address: UInt32, size: Int) -> UInt32 { 0 }
    @inlinable public mutating func specialCycle(at address: UInt32, size: Int) {}
    /// No board claims cacheable memory unless it says so: KEN# inactive, nothing is cached.
    @inlinable public mutating func cacheable(at address: UInt32) -> Bool { false }
    /// The bus never fails unless the board says so.
    @inlinable public mutating func takeBusFault() -> i860XpBusFault? { nil }
}
