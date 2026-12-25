// RESET (fresh state, CS8 from the INT pin, epsr identity), instruction-cache and TLB
// invalidation, and the idle-loop state comparison.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   section 7.8 and Table 7-2 (state after RESET); page 3-7 (CS8).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   §7.8, Table 7-2  execution starts at 0xFFFFFF00 in single-instruction mode; caches flushed;
//             dirbase DPS, BL and ATE cleared; CS8 from the INT pin; epsr read-only fields set,
//             IL, WP, PBM and BE cleared; in psr the U, IM, BR and BW bits are 0. Undefined registers are zero.
//   §7.9      after RESET execution is at supervisor level (U = 0).
//   page 3-6  ITI flushes the instruction cache and TLB (flushFetchCache, emptyPageCache).
// N11 rules, by section of data book 240874-001:
//   Table 2.11  N11 reset values (i860XpModel.resetEPSR).
// hasSameState is a host idle-loop check with no manual counterpart.

@usableFromInline enum Resetter {
    /// Built in place (no second processor on the stack, which debug builds pay for in frame
    /// size). `compilesTraces` is the host's setting, not processor state, so it survives.
    static func reset(_ cpu: inout i860Xp, interruptPin: Bool = true, model: i860XpModel = .n11) {
        let traces = cpu.traceTable
        cpu = i860Xp(model: model)
        cpu.c[.dirbase] = interruptPin ? Consts.dirbaseCS8 : 0
        cpu.c[.epsr] = model.resetEPSR
        cpu.stopped = false
        cpu.traceTable = traces
    }

    @inlinable static func flushFetchCache(_ cpu: inout i860Xp) {
        cpu.wideCache = nil
    }

    @inlinable static func emptyPageCache(_ cpu: inout i860Xp) {
        cpu.pageCache.empty()
        cpu.readPageMemo.wipe()
        cpu.writePageMemo.wipe()
        cpu.fetchPageMemo.wipe()
    }

    // MARK: idle-loop detection — architectural state plus the obligations that steer the next cycle

    static func hasSameState(_ cpu: borrowing i860Xp, as other: borrowing i860Xp) -> Bool {
        sequencingMatches(cpu, other)
            && dualModeMatches(cpu, other)
            && specialRegistersMatch(cpu, other)
            && pipelinesMatch(cpu, other)
            && registerFilesMatch(cpu, other)
    }

    @inlinable static func sequencingMatches(_ a: borrowing i860Xp, _ b: borrowing i860Xp) -> Bool {
        a.pc == b.pc && a.stopped == b.stopped && a.c == b.c && a.firUnread == b.firUnread
    }

    @inlinable static func dualModeMatches(_ a: borrowing i860Xp, _ b: borrowing i860Xp) -> Bool {
        a.mode == b.mode && a.notes == b.notes
    }

    @inlinable static func specialRegistersMatch(_ a: borrowing i860Xp, _ b: borrowing i860Xp) -> Bool {
        (a.kr, a.ki, a.t, a.merge) == (b.kr, b.ki, b.t, b.merge) && (a.ccuCount, a.ccuState) == (b.ccuCount, b.ccuState)
            && a.tMaskedPrecision == b.tMaskedPrecision
    }

    @inlinable static func pipelinesMatch(_ a: borrowing i860Xp, _ b: borrowing i860Xp) -> Bool {
        a.adder == b.adder && a.multiplier == b.multiplier && a.loader == b.loader && a.graphics == b.graphics
    }

    @inlinable static func registerFilesMatch(_ a: borrowing i860Xp, _ b: borrowing i860Xp) -> Bool {
        a.r.sameBits(as: b.r) && a.f.sameBits(as: b.f)
    }
}
