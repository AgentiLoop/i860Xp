// The i860 XP's inquiry (snoop) cycle as a call a board makes: another bus master is about to
// read or write a line the processor may cache.
// Manual: Intel i860 XP (N11) Microprocessor Data Book, 240874-001, May 1991.
//
// N11 rules, by section of data book 240874-001:
//   §3.3      both caches are snooped by externally generated inquiry cycles; the result is
//             presented on HIT# and HITM#.
//   Table 3.3 INV = 0: M and E become S, a modified line written back; INV = 1: every state
//             becomes I, a modified line written back.
//   §3.2.4.1  the instruction cache implements only S and I.
//   §4.2.19   HIT# when the inquiry hits a valid line in either cache.
//   §4.2.20   HITM# when it hits a modified data-cache line (which is then written back).
// The address is a bus address and the line 32 bytes. Pins, timing, FLINE# and EADS# windows are
// not modelled: the inquiry and any write-back happen within the call. The N10 has no snooping.

/// What an inquiry found: HIT# and HITM#.
public struct SnoopResult: Sendable, Equatable {
    /// HIT#: a valid line in the data or the instruction cache.
    public var hit: Bool
    /// HITM#: a modified data-cache line, now written back through the bus.
    public var modified: Bool

    public init(hit: Bool, modified: Bool) { (self.hit, self.modified) = (hit, modified) }
}

extension i860Xp {
    /// An inquiry for the 32-byte line holding bus address `address`. A modified data line is
    /// written back through `memory` first. With `invalidate` (INV) the line leaves both caches;
    /// without, it stays as shared. Call it before another master reads (`invalidate: false`) or
    /// writes (`invalidate: true`) memory a board lets the XP cache.
    public mutating func snoop<Bus: i860XpBus>(at address: UInt32, invalidate: Bool, memory: inout Bus) -> SnoopResult {
        let data = DataCacheUnit.snoop(&self, address, invalidate: invalidate, memory: &memory)
        let code = wideCache?.snoop(address, invalidate: invalidate) ?? false
        return SnoopResult(hit: data != nil || code, modified: data == .modified)
    }
}
