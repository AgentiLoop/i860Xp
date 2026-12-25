// Instruction sequencing.
// Sources: Intel 240329-003 (December 1989) and 240875-001 (May 1991).
//   §6.8      in dual-instruction mode the unit of execution is a 64-bit aligned pair, the
//             floating-point half in the low word; otherwise it is one instruction.
//   §6.8, §5.8  the D bit is read in floating-point instructions and in fnop (shrd r0,r0,r0);
//             fnop, a core instruction, cannot begin dual-instruction mode.
//   §6.8.1    rules 2 and 3 need the floating-point half first.
//   psr KNF   the next floating-point instruction is suppressed except for its D bit.
//   §5.11     a delayed transfer executes "one more sequential instruction", in dual mode a pair.
//   §7.2      fir gets the trapped instruction, in dual mode the pair's floating-point half.
//   §7.3      the lock watchdog counts instructions. §7.7 INT traps while IM is set.
// Host policy: a budget stops `run` after the unit that reaches it. Two register-only
// instructions cached together may run without looking at the INT pin or the host's attention
// flag between them, since neither can have changed. No cycle timing (Appendix C).

@usableFromInline enum Stepper {

    // MARK: running

    /// Executes units until `count` instructions have been issued or the host wants attention.
    @inlinable @discardableResult
    static func run<Bus: i860XpBus>(_ cpu: inout i860Xp, memory: inout Bus, instructions count: Int) -> Int {
        guard count > 0, !cpu.stopped else { return 0 }
        let started = cpu.executed
        let allowance = UInt64(count)
        // The host may want attention already, and then one unit is all it allows. A trace is many,
        // so a call never starts with one; later units run only once the flag has been seen clear.
        var tracing = false
        repeat {
            let origin = cpu.pc
            let mayTrace = tracing
            tracing = cpu.traceTable != 0
            guard let line = Fetcher.cachedLine(&cpu, at: origin) else {
                cycle(&cpu, memory: &memory)
                continue
            }
            let refusal: UInt8 = origin & 4 == 0 ? 0x40 : 0x80
            if mayTrace && line.lane & refusal == 0 {
                let remaining = allowance - (cpu.executed &- started)
                switch TraceRunner.run(&cpu, line, from: origin, budget: remaining, memory: &memory) {
                case .ran: continue
                case .branched, .chores:
                    finishUnit(&cpu, memory: &memory)
                    continue
                case .declined: break
                }
            }
            switch quietLane(&cpu, line, from: origin, memory: &memory) {
            case .done: continue
            case .pinOnly: pollInterruptPin(&cpu, memory: &memory)
            case .needsChores: finishUnit(&cpu, memory: &memory)
            case .declined:
                runUnit(&cpu, line.pair, at: origin, memory: &memory)
                if cpu.completion.isTrap { cpu.enterTrap(cpu.pc) }
                finishUnit(&cpu, memory: &memory)
            }
        } while cpu.executed &- started < allowance && !memory.needsAttention
        return Int(cpu.executed &- started)
    }

    /// One unit: an instruction, or a pair in dual-instruction mode, with any delay slot.
    @inlinable static func cycle<Bus: i860XpBus>(_ cpu: inout i860Xp, memory: inout Bus) {
        fetchUnit(&cpu, at: cpu.pc, memory: &memory)
        if cpu.completion.isTrap { cpu.enterTrap(cpu.pc) }
        finishUnit(&cpu, memory: &memory)
    }

    /// Between units: the mode moves on, the lock watchdog looks, then the interrupt pin.
    @inlinable @inline(__always) static func finishUnit<Bus: i860XpBus>(_ cpu: inout i860Xp, memory: inout Bus) {
        if cpu.completion != .resumed && !cpu.mode.isIdle { cpu.mode.advance(to: cpu.pc) }
        TrapUnit.watchLock(&cpu)
        pollInterruptPin(&cpu, memory: &memory)
    }

    // MARK: one unit

    /// Fetches and runs the unit at `base`. A fetch that faults counts as one instruction.
    @inlinable static func fetchUnit<Bus: i860XpBus>(_ cpu: inout i860Xp, at base: UInt32, memory: inout Bus) {
        guard let pair = Fetcher.pair(&cpu, at: base, memory: &memory) else {
            cpu.pc = base
            cpu.executed &+= 1
            return TrapUnit.raise(&cpu, Consts.psrIAT)
        }
        runUnit(&cpu, pair, at: base, memory: &memory)
    }

    /// Runs the unit at `base`, whose aligned 64 bits are `pair`. Afterwards pc is the next
    /// instruction's address, or, after a trap, the address fir is to name.
    @inlinable static func runUnit<Bus: i860XpBus>(_ cpu: inout i860Xp, _ pair: UInt64, at base: UInt32, memory: inout Bus) {
        let upper = UInt32(truncatingIfNeeded: pair >> 32)
        cpu.pc = base
        if base & 4 != 0 {
            issue(&cpu, upper, memory: &memory)
        } else if cpu.mode.dual {
            // "When a trap instruction causes a trap in dual-instruction mode, the floating-point
            // instruction has neither completed execution …" (240875-001 §8.6.1 rule 5).
            let lower = UInt32(truncatingIfNeeded: pair)
            cpu.completion = .sequential
            if upper & Consts.opcodeMask != Consts.opcodeTrap {
                issue(&cpu, lower, memory: &memory)
                cpu.notes.companionReported = lower & Consts.opcodeMask == Consts.opcodeFP && !cpu.notes.suppressed
            }
            if cpu.completion == .sequential {
                cpu.pc = base &+ 4
                issue(&cpu, upper, memory: &memory)
            }
            settleNotes(&cpu)
        } else {
            issue(&cpu, UInt32(truncatingIfNeeded: pair), memory: &memory)
        }
        switch cpu.completion {
        case .sequential: cpu.pc &+= 4
        case .trapped: cpu.pc = base
        case .transferred, .resumed, .trappedInSlot: break
        }
    }

    /// Issues the instruction at pc.
    @inlinable static func issue<Bus: i860XpBus>(_ cpu: inout i860Xp, _ instruction: UInt32, memory: inout Bus) {
        cpu.executed &+= 1
        cpu.completion = .sequential
        let isFP = instruction & Consts.opcodeMask == Consts.opcodeFP
        let hasD = cpu.pc & 4 == 0 && instruction & Consts.dualBit != 0
            && (isFP || (cpu.mode.dual && instruction == Consts.fnopDual))
        if hasD && cpu.mode.dual { cpu.mode.pairsOwed = 2 }
        if isFP && cpu.c.psr(Consts.psrKNF) {
            cpu.setPSR(Consts.psrKNF, false)
            cpu.notes.suppressed = cpu.mode.dual
        } else {
            Dispatcher.runQuiet(&cpu, instruction, memory: &memory)
        }
        // In single mode the switch belongs to the instruction after this one, so a trap here
        // leaves DS clear and the instruction asks again when it is executed again.
        if hasD && !cpu.mode.dual && !cpu.completion.isTrap { cpu.mode.pairsOwed = 1 }
    }

    /// Ends a pair: the compare's CC is written, and a suppression whose core half trapped is
    /// put back so that the pair can be retried.
    @inlinable static func settleNotes(_ cpu: inout i860Xp) {
        if let verdict = cpu.notes.compareCC { cpu.setPSR(Consts.psrCC, verdict) }
        if cpu.notes.suppressed && cpu.completion.isTrap { cpu.setPSR(Consts.psrKNF, true) }
        cpu.notes = PairNotes()
    }

    // MARK: delay slots

    /// Runs the unit after the delayed transfer at pc. True when it completed, with pc back at
    /// the transfer; false when it trapped, with pc at the address for fir.
    @inlinable @inline(__always) static func runSlot<Bus: i860XpBus>(_ cpu: inout i860Xp, memory: inout Bus) -> Bool {
        let origin = cpu.pc
        let slot = origin &+ 4
        if !quietSlot(&cpu, slot, memory: &memory) {
            // The transfer's own pair is over, whatever its slot does.
            cpu.completion = .sequential
            settleNotes(&cpu)
            cpu.mode.advance(to: slot)
            fetchUnit(&cpu, at: slot, memory: &memory)
        }
        if cpu.completion.isTrap {
            cpu.completion = .trappedInSlot
            return false
        }
        cpu.pc = origin
        return true
    }

    // MARK: quiet lane

    /// What is left to do after the lane: nothing, the INT-pin poll (the bus was used, or a
    /// branch may have closed a loop), everything `finishUnit` does, or the whole unit.
    @usableFromInline enum LaneResult { case done, pinOnly, needsChores, declined }

    /// Single-instruction mode with no switch promised, no KNF and no locked sequence. A core
    /// instruction or an FP instruction without the D bit then needs none of `issue`'s tests.
    @inlinable @inline(__always) static func isQuiet(_ cpu: inout i860Xp) -> Bool {
        cpu.mode.isIdle && !cpu.c.psr(Consts.psrKNF) && cpu.lockState == .none
    }

    /// Issues from a cached line, up to its end or to the first instruction after which the
    /// outside world has to be looked at.
    @inlinable @inline(__always)
    static func quietLane<Bus: i860XpBus>(_ cpu: inout i860Xp, _ line: FetchedPair, from origin: UInt32,
                                         memory: inout Bus) -> LaneResult {
        var traits = origin & 4 != 0 ? line.lane >> 1 : line.lane
        guard traits & 1 != 0, isQuiet(&cpu) else { return .declined }
        var words = origin & 4 != 0 ? line.pair >> 32 : line.pair
        while true {
            cpu.executed &+= 1
            cpu.completion = .sequential
            Dispatcher.runQuiet(&cpu, UInt32(truncatingIfNeeded: words), memory: &memory)
            if cpu.completion.isTrap {
                cpu.enterTrap(cpu.pc)
                return .needsChores
            }
            if cpu.completion == .sequential { cpu.pc &+= 4 }
            if traits & 0x04 != 0 { return .needsChores }
            if traits & 0x10 != 0 { return .pinOnly }
            guard cpu.pc & 4 != 0, line.lane & 2 != 0 else { return .done }
            traits = line.lane >> 1
            words >>= 32
        }
    }

    /// The usual delay slot of a quiet processor: one cached, lane-eligible word. False, with
    /// nothing done, when the slot needs the full path.
    @inlinable @inline(__always)
    static func quietSlot<Bus: i860XpBus>(_ cpu: inout i860Xp, _ slot: UInt32, memory: inout Bus) -> Bool {
        guard isQuiet(&cpu), let line = Fetcher.cachedLine(&cpu, at: slot) else { return false }
        let high = slot & 4 != 0
        guard (high ? line.lane >> 1 : line.lane) & 1 != 0 else { return false }
        cpu.pc = slot
        cpu.executed &+= 1
        cpu.completion = .sequential
        Dispatcher.runQuiet(&cpu, UInt32(truncatingIfNeeded: high ? line.pair >> 32 : line.pair), memory: &memory)
        return true
    }

    // MARK: interrupts

    /// INT in epsr follows the pin. A failed bus cycle is reported first and cannot be masked;
    /// INT traps between instructions while IM is set and no locked sequence is open (§5.14).
    /// True when a trap was entered.
    @inlinable @inline(__always) @discardableResult
    static func pollInterruptPin<Bus: i860XpBus>(_ cpu: inout i860Xp, faults: Bool = true, memory: inout Bus) -> Bool {
        if faults, let fault = memory.takeBusFault(), N11Features.busFaultTrap(&cpu, fault) { return true }
        let asserted = memory.interruptRequest
        cpu.c[.epsr] = cpu.c[.epsr] & ~Consts.epsrInterruptBit | (asserted ? Consts.epsrInterruptBit : 0)
        guard asserted, cpu.c.psr(Consts.psrIM), cpu.lockState == .none else { return false }
        cpu.setPSR(Consts.psrIN, true)
        cpu.completion = .trapped
        cpu.enterTrap(cpu.pc)
        return true
    }

    /// The poll after a bus access inside a trace, then the host's attention flag, which would
    /// stop the run loop here. 0 nothing, 1 a trap was entered, 2 attention.
    @inlinable static func tracePoll<Bus: i860XpBus>(_ cpu: inout i860Xp, faults: Bool, memory: inout Bus) -> UInt32 {
        if pollInterruptPin(&cpu, faults: faults, memory: &memory) { return 1 }
        return memory.needsAttention ? 2 : 0
    }
}
