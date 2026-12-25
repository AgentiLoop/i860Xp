// Branch unit — unconditional and call (br/call), CC-tested (bc, bnc, .t forms), bte/btne, bri with
// return-from-trap, calli, bla and the core-escape group (lock, unlock, calli, intovr).
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix A (br, call, bc, bnc, bc.t, bnc.t, bte, btne, bri, calli, bla, intovr and their delay
//   slots); page B-5 (core-escape opcodes).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  br, call, bri, calli and bla "execute one more sequential instruction"; bc and
//             bnc have no delay slot; bc.t and bnc.t run their slot only when taken, else
//             "skip next sequential instruction".
//   Appendix A, 240875-001 page 7-18  call and calli first link: "r1 <- address of next sequential
//             instruction + 4 (or + 8 in dual mode)", then run the slot (pastSlot).
//   Appendix A  bri/calli use the original contents of src1 even if the slot changes it.
//   Appendix A  bla: LCC-temp from src2 >= -src1 (signed), slot, branch on LCC, then
//             LCC <- LCC-temp (LoopCount, settle .loop).
//   Appendix D  the D (delayed) column: bc.t, bnc.t, bla, br, bri, call, calli.
//   §4.2.4.6, §7.2.3  bri with a trap bit set copies PU to U and PIM to IM after its slot, clears the
//             trap bits and takes the mode from DIM and DS.
//   §6.8.1 rule 1  bc/bnc paired with an FP compare test CC as it was before it (PairNotes).
//   page B-5  the core escape's own opcode is bits 4..0: lock 1, calli 2, intovr 4, unlock 7;
//             everything else is reserved and traps.
//   §5.9      intovr traps when epsr OF is set and does not clear it.
//   §5.14     lock and unlock (see Traps.swift).
// N11 rules, by section of data book 240874-001:
//   §10      codes 8-11 ldio, stio, ldint, scyc (Model.swift).

@usableFromInline enum BranchOps {

    // MARK: targets, relative to the branch's own address

    @inlinable @inline(__always) static func longTarget(_ cpu: inout i860Xp, _ opword: UInt32) -> UInt32 {
        InstructionWord(opword).longTarget(at: cpu.pc)
    }

    @inlinable @inline(__always) static func shortTarget(_ cpu: inout i860Xp, _ opword: UInt32) -> UInt32 {
        InstructionWord(opword).shortTarget(at: cpu.pc)
    }

    // MARK: deciding now, landing after the delay slot

    /// A delayed transfer the branch unit has decided on, handed back to the decoder as a value.
    /// The decoder runs the delay slot and lands it with `settle`; a branch never runs its slot.
    @usableFromInline struct PendingTransfer: Sendable, Equatable {
        /// What happens on landing besides the jump.
        @usableFromInline enum Effect: Sendable, Equatable {
            case none
            /// bla: LCC decides the jump, then takes the new verdict.
            case loop(continues: Bool)
            /// bri: if a trap bit was set when it was issued, it leaves a trap handler.
            case resume(leavingHandler: Bool)
        }

        @usableFromInline let target: UInt32
        @usableFromInline let effect: Effect

        @inlinable init(target: UInt32, effect: Effect = .none) { self.target = target; self.effect = effect }
    }

    @inlinable @inline(__always) static func land(_ cpu: inout i860Xp, at destination: UInt32) {
        cpu.pc = destination
        cpu.completion = .transferred
    }

    /// The address after the one more sequential instruction, which is a pair when it will be
    /// executed in dual-instruction mode.
    @inlinable @inline(__always) static func pastSlot(_ cpu: inout i860Xp) -> UInt32 {
        cpu.pc &+ (cpu.mode.isDual(at: cpu.pc &+ 4) ? 12 : 8)
    }

    /// Runs the delay slot behind the branch at pc, then lands the transfer. A trap in the slot
    /// abandons the transfer, which the handler starts again.
    @inlinable @inline(never) static func settle<Bus: i860XpBus>(_ cpu: inout i860Xp, _ transfer: PendingTransfer, memory: inout Bus) {
        let past = pastSlot(&cpu)
        guard Stepper.runSlot(&cpu, memory: &memory) else { return }
        land(&cpu, at: transfer.target)
        switch transfer.effect {
        case .none: break
        case .loop(let continues):
            // Appendix A tests LCC after the slot has executed.
            if !cpu.c.psr(Consts.psrLCC) { cpu.pc = past }
            cpu.setPSR(Consts.psrLCC, continues)
        case .resume(let leavingHandler):
            if leavingHandler { TrapUnit.leaveTrap(&cpu) }
        }
    }

    // MARK: unconditional, delayed

    @inlinable @inline(__always) static func branch(_ cpu: inout i860Xp, _ opword: UInt32, linking: Bool) -> PendingTransfer {
        let target = longTarget(&cpu, opword)
        if linking { cpu.setR(1, pastSlot(&cpu)) }
        return PendingTransfer(target: target)
    }

    // MARK: condition code

    /// bc / bnc: no delay slot. A compare beside it in dual mode has not written CC yet.
    @inlinable @inline(__always) static func branchOnCC(_ cpu: inout i860Xp, _ opword: UInt32, when wanted: Bool) {
        land(&cpu, at: cpu.c.psr(Consts.psrCC) == wanted ? longTarget(&cpu, opword) : cpu.pc &+ 4)
    }

    /// bc.t / bnc.t: the instruction after the branch executes only if the branch goes ahead (PRM, bc.t); on a branch not taken it is skipped.
    @inlinable @inline(__always) static func branchOnCCTaken(_ cpu: inout i860Xp, _ opword: UInt32,
                                                             when wanted: Bool) -> PendingTransfer? {
        guard cpu.c.psr(Consts.psrCC) == wanted else {
            land(&cpu, at: pastSlot(&cpu))
            return nil
        }
        return PendingTransfer(target: longTarget(&cpu, opword))
    }

    /// bte / btne: compare against r[src2], no delay slot.
    @inlinable @inline(__always) static func compareBranch(_ cpu: inout i860Xp, _ opword: UInt32, _ value: UInt32,
                                                           equal wanted: Bool) {
        let same = value == cpu.r[InstructionWord(opword).source2]
        land(&cpu, at: same == wanted ? shortTarget(&cpu, opword) : cpu.pc &+ 4)
    }

    // MARK: indirect

    /// bri: whether it leaves a trap handler is settled by the trap bits "at the time bri is
    /// executed"; they are cleared only after the slot.
    @inlinable @inline(__always) static func branchIndirect(_ cpu: inout i860Xp, _ opword: UInt32) -> PendingTransfer {
        PendingTransfer(target: cpu.r[InstructionWord(opword).source1],
                        effect: .resume(leavingHandler: cpu.c[.psr] & Consts.psrTrapBits != 0))
    }

    /// calli: the target is read before r1 is linked and before the slot can change it.
    @inlinable @inline(__always) static func callIndirect(_ cpu: inout i860Xp, _ opword: UInt32) -> PendingTransfer {
        let destination = cpu.r[InstructionWord(opword).source1]
        cpu.setR(1, pastSlot(&cpu))
        return PendingTransfer(target: destination)
    }

    // MARK: loop

    /// bla: add step to the counter now; branch on the LCC an earlier bla left.
    @inlinable @inline(__always) static func branchLoop(_ cpu: inout i860Xp, _ opword: UInt32) -> PendingTransfer {
        let word = InstructionWord(opword)
        let count = LoopCount.step(cpu.r[word.source2], by: cpu.r[word.source1])
        cpu.setR(word.source2, count.next)
        return PendingTransfer(target: word.shortTarget(at: cpu.pc), effect: .loop(continues: count.continues))
    }

    /// bla's counter arithmetic as a pure decision: the new counter, and whether the loop
    /// continues next time (LCC), i.e. counter + step has not gone negative.
    @usableFromInline struct LoopCount {
        @usableFromInline let next: UInt32
        @usableFromInline let continues: Bool

        @inlinable @inline(__always) init(next: UInt32, continues: Bool) { self.next = next; self.continues = continues }

        @inlinable @inline(__always) static func step(_ counter: UInt32, by step: UInt32) -> LoopCount {
            let sum = Int64(Int32(bitPattern: counter)) + Int64(Int32(bitPattern: step))
            return LoopCount(next: step &+ counter, continues: sum >= 0)
        }
    }

    // MARK: opcode 0x13

    @usableFromInline enum Escape: UInt32 {
        case lock = 1, calli = 2, intovr = 4, unlock = 7
    }

    @inlinable static func coreEscape<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        switch Escape(rawValue: opword & 0x1F) {
        case .lock?: TrapUnit.beginInterlock(&cpu)
        case .unlock?: TrapUnit.endInterlock(&cpu)
        case .calli?: settle(&cpu, callIndirect(&cpu, opword), memory: &memory)
        case .intovr?: if cpu.c[.epsr] & Consts.epsrOF != 0 { cpu.unrecognized() }
        case nil: if !N11Features.escape(&cpu, opword, code: opword & 0x1F, memory: &memory) { cpu.unrecognized() }
        }
    }
}
