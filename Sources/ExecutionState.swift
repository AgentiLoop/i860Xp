// What the sequencer keeps between and within instructions.
// Sources: Intel i860 Microprocessor Family Programmer's Reference Manual, 240875-001 (May 1991)
// and i860 64-Bit Microprocessor Programmer's Reference Manual, 240329-003 (December 1989).
//   §6.8, Figure 6-11 (240329-003)  entry to and exit from dual-instruction mode (ModeSchedule).
//   psr DIM, DS (240329-003 pages 3-4, 7-2)  the two bits a trap saves the schedule in.
//   §6.8.1 rules 1 and 5  a compare's CC reaches psr after the pair's core half (PairNotes).
//   psr KNF (page 3-4)  a suppressed instruction whose core half traps must be suppressed again.

/// How the instruction just issued ended.
@usableFromInline enum Completion: UInt8, Sendable {
    /// Go on with the next instruction in sequence.
    case sequential
    /// The instruction has set pc itself.
    case transferred
    /// As `transferred`, by a bri that left a trap handler: the instruction mode for the target
    /// has been restored and must not move on before the target has run.
    case resumed
    /// Abandoned by a trap condition.
    case trapped
    /// A delayed transfer abandoned by a trap in its delay slot.
    case trappedInSlot

    @inlinable @inline(__always) var isTrap: Bool { rawValue >= Completion.trapped.rawValue }
}

/// The instruction mode, as a count of what §6.8 promises. A D bit met in single mode promises
/// one pair, after one more instruction. A D bit met in dual mode promises the next pair and,
/// because leaving takes "one more pair", the pair after it.
@usableFromInline struct ModeSchedule: Equatable, Sendable {
    /// The instructions being issued form a 64-bit pair.
    @usableFromInline var dual = false
    /// Pairs promised beyond the instructions being issued.
    @usableFromInline var pairsOwed: UInt8 = 0

    @inlinable init(dual: Bool = false, pairsOwed: UInt8 = 0) { (self.dual, self.pairsOwed) = (dual, pairsOwed) }

    @inlinable @inline(__always) var isIdle: Bool { !dual && pairsOwed == 0 }

    /// DS: the next instruction will be executed in the other mode.
    @inlinable var switchesNext: Bool { dual == (pairsOwed == 0) }

    /// The mode of the instruction at `address` when it follows the one being issued. Modes
    /// change on 64-bit boundaries only.
    @inlinable @inline(__always) func isDual(at address: UInt32) -> Bool { address & 4 == 0 ? pairsOwed > 0 : dual }

    @inlinable @inline(__always) mutating func advance(to address: UInt32) {
        guard address & 4 == 0 else { return }
        dual = pairsOwed > 0
        if dual { pairsOwed -= 1 }
    }

    /// The schedule DIM and DS describe (bri, 240875-001 page 7-18).
    @inlinable init(savedDual: Bool, savedSwitch: Bool) { self.init(dual: savedDual, pairsOwed: savedDual == savedSwitch ? 0 : 1) }
}

/// What the floating-point half of a pair leaves to be done when the core half has ended.
@usableFromInline struct PairNotes: Equatable, Sendable {
    /// The CC a compare decided; psr takes it last, so the core half neither sees nor replaces it.
    @usableFromInline var compareCC: Bool?
    /// KNF suppressed the floating-point half.
    @usableFromInline var suppressed = false
    /// The floating-point half was executed, and so has reported any result exception owed before
    /// the pair. What it owes itself is for the next instruction (§7.4.2), not its own core half.
    @usableFromInline var companionReported = false
    @inlinable init() {}
}
