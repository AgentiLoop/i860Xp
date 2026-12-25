import Testing
@testable import i860Xp

/// Rules of Intel's manuals on traps, returns and pipeline status that other suites do not reach.
/// 240329-003 is the December 1989 programmer's reference, 240875-001 the May 1991 one.
@Suite struct ManualSequencingTests {

    /// 240875-001 §10.1.2: "The trap handler must execute ld.c fir, rdest once for each trap.
    /// Failure to do so prevents fir from receiving the address of the next trap."
    @Test func firWaitsUntilItHasBeenRead() {
        var (cpu, bus) = machine([Asm.nop, Asm.trap, Asm.nop, Asm.trap])
        bus.load([Asm.ldc(.fir, 4), Asm.ldc(.fir, 5)], at: 0xFFFF_FF00)
        step(&cpu, &bus, 2)
        #expect(cpu[.fir] == 0x1004)
        cpu.pc = 0x100C
        step(&cpu, &bus, 1)
        #expect(cpu.pc == 0xFFFF_FF00 && cpu[.fir] == 0x1004, "unread, so it kept the first address")
        step(&cpu, &bus, 2)
        #expect(cpu[r: 4] == 0x1004 && cpu[r: 5] == 0xFFFF_FF04, "then the ld.c's own address")
        cpu.pc = 0x100C
        step(&cpu, &bus, 1)
        #expect(cpu[.fir] == 0x100C)
    }

    /// 240875-001 page 7-18: bri executes one more instruction, then copies PU and PIM and clears
    /// the trap bits. The slot therefore still sees them, and still runs in supervisor mode.
    @Test func briRestoresAfterItsSlot() {
        var (cpu, bus) = machine([Asm.bri(8), Asm.ldc(.psr, 5)])
        let entered = Consts.psrIT | Consts.psrPU | Consts.psrPIM
        cpu[.psr] = entered
        cpu[r: 8] = 0x2000
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 5] == entered)
        #expect(cpu.pc == 0x2000)
        #expect(cpu[.psr] == Consts.psrPU | Consts.psrPIM | Consts.psrU | Consts.psrIM)
    }

    /// The four cases of bri's DS and DIM table, by the number of instructions the target issues
    /// before the mode is the one named.
    @Test(arguments: [(false, false), (false, true), (true, true), (true, false)])
    func briResumesTheMode(dim: Bool, ds: Bool) {
        var (cpu, bus) = machine([Asm.bri(8), Asm.nop])
        cpu[.psr] = Consts.psrIT | (dim ? Consts.psrDIM : 0) | (ds ? Consts.psrDS : 0)
        // A dual branch is resumed at its own, high, word (240875-001 §10.1.4.1).
        let target: UInt32 = !dim && ds ? 0x2004 : 0x2000
        cpu[r: 8] = target
        bus.load([Asm.fnop, Asm.nop, Asm.fnop, Asm.nop], at: 0x2000)
        step(&cpu, &bus, 2)
        #expect(cpu.pc == target && cpu.mode.dual == dim)
        let before = cpu.executed
        cpu.cycle(memory: &bus)
        #expect(cpu.executed - before == (dim ? 2 : 1))
        #expect(cpu.mode.dual == (dim != ds))
    }

    /// 240874-001 §2.2.4: AI "is set … when a trap occurs on an instruction with autoincrement",
    /// also when that instruction is in a delay slot; bla counts as one.
    @Test func autoincrementIsMarkedInADelaySlot() {
        let load = Asm.fld(0, 2, 4, size: 8, increment: true)
        for (transfer, slot, marked) in [(Asm.br(4), load, true), (Asm.bla(5, 6, 4), Asm.trap, true), (Asm.br(4), Asm.trap, false)] {
            var (cpu, bus) = machine([transfer, slot])
            cpu[r: 2] = 0x2004
            cpu.cycle(memory: &bus)
            #expect(cpu.pc == Consts.vectorAddress && cpu[.epsr] & Consts.epsrDI != 0)
            #expect((cpu[.epsr] & Consts.epsrAI != 0) == marked)
        }
    }

    /// A pst.d that faults is executed again, so PM must not have shifted (240329-003 §7.2).
    @Test func aFaultingPixelStoreKeepsItsMask() {
        var (cpu, bus) = machine([Asm.pstd(4, 0, 2), Asm.nop])
        cpu[r: 2] = 0x2004                        // misaligned
        cpu[.psr] = 0xA500_0000 | 1 << 22         // 16-bit pixels
        step(&cpu, &bus, 1)
        #expect(cpu.psr(Consts.psrDAT) && cpu[.psr] >> 24 == 0xA5)
        cpu[r: 2] = 0x2000
        cpu.pc = 0x1000
        step(&cpu, &bus, 1)
        #expect(cpu[.psr] >> 24 == 0x0A)
    }

    /// 240329-003 §3.8: IRP, MRP and ARP are "set when the result in the last stage of the
    /// corresponding pipeline is double precision", whatever put it there.
    @Test func precisionBitsFollowTheLastStage() {
        let bits = Consts.fsrIRP | Consts.fsrMRP | Consts.fsrARP
        let cases: [(UInt32, UInt32, UInt32)] = [
            (Asm.fp(0x50, 2, 4, 6, Asm.dd), Consts.fsrIRP, Consts.fsrIRP),                 // faddp
            (Asm.fp(0x5A, 2, 0, 6, Asm.dd | Asm.piped), Consts.fsrIRP, Consts.fsrIRP),     // pform
            (Asm.fp(0x49, 2, 4, 6, Asm.ss), Consts.fsrIRP, 0),                             // fiadd.ss
            (Asm.fp(0x30, 2, 4, 6, Asm.dd), Consts.fsrARP, Consts.fsrARP),                 // fadd.dd
            (Asm.fp(0x30, 2, 4, 6, Asm.ss), Consts.fsrARP, 0),
            (Asm.fp(0x20, 2, 4, 6, Asm.sd), Consts.fsrMRP, Consts.fsrMRP),                 // fmul.sd
            (Asm.fp(0x20, 2, 4, 6, Asm.ss), Consts.fsrMRP, 0),
        ]
        for (word, bit, expected) in cases {
            var (cpu, bus) = machine([word, Asm.nop])
            cpu[.fsr] = expected == 0 ? bits : 0
            step(&cpu, &bus, 1)
            #expect(cpu[.fsr] & bit == expected, "0x\(String(word, radix: 16))")
        }
    }

    /// 240329-003 §6.2.4: a scalar operation of the multiplier unit "passes through all stages of
    /// the pipeline", so what was in them is lost, for frcp, frsqr and fmlow too.
    @Test(arguments: [UInt32(0x22), 0x23, 0x21]) func scalarOnlyMultipliesPassThroughThePipeline(operation: UInt32) {
        var (cpu, bus) = machine([Asm.fp(operation, 0, 4, 6, Asm.dd), Asm.nop])
        for _ in 0..<3 { cpu.multiplier.advance(taking: .fresh(payload: 99, wide: true), stages: 2) }
        cpu.setFPair(4, 4.0.bitPattern)
        step(&cpu, &bus, 1)
        #expect(cpu.multiplier.output(assuming: 2).value == cpu.fPair(6))
        #expect(cpu.multiplier.entry == PipeSlot())
    }

    /// f1 always reads as zero (§3.2), also as the source of an operation that stores into it.
    @Test(arguments: [0, 1]) func nothingIsForwardedThroughTheZeroRegisters(register: Int) {
        var (cpu, bus) = machine([Asm.fp(0x30, register, 2, register, Asm.piped), Asm.nop])
        cpu[f: 2] = Float(3).bitPattern
        cpu.adder.exit = .fresh(payload: UInt64(Float(5).bitPattern), wide: false)
        step(&cpu, &bus, 1)
        #expect(cpu.adder.entry.single == Float(3).bitPattern)
    }

    /// §6.8.1 rule 5 when the core half traps: the compare has been executed and its CC stands.
    @Test func aCompareBesideATrapHasBeenExecuted() {
        var (cpu, bus) = machine([Asm.fp(0x34, 2, 3, 0, Asm.piped | Asm.dual), Asm.ldl(0, 2, 5)])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        (cpu[f: 2], cpu[f: 3], cpu[r: 2]) = (Float(2).bitPattern, Float(1).bitPattern, 1)
        cpu.cycle(memory: &bus)
        #expect(cpu.psr(Consts.psrDAT) && cpu.psr(Consts.psrCC) && cpu[.fir] == 0x1000)
    }

    /// §7.3 counts instructions, so a sequence of pairs is held to the same number.
    @Test func theLockLimitCountsBothHalvesOfAPair() {
        let pair = [Asm.fnop | Asm.dual, Asm.nop]
        var (cpu, bus) = machine([Asm.fnop | Asm.dual, 0x13 << 26 | 1] + (0..<40).flatMap { _ in pair })
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        while cpu.pc != Consts.vectorAddress && cpu.executed < 80 { cpu.cycle(memory: &bus) }
        #expect(cpu.psr(Consts.psrIT) && cpu[.epsr] & Consts.epsrIL != 0)
        #expect((33...34).contains(cpu.executed - cpu.lockedAt))
    }

    /// 240875-001 §8.6.1 rules 5 and 6: trap takes its trap before its companion has run, intovr after.
    @Test(arguments: [Asm.trap, Asm.intovr]) func onlyIntovrRunsItsCompanion(core: UInt32) {
        var (cpu, bus) = machine([Asm.fp(0x30, 2, 3, 4, Asm.piped | Asm.dual), core])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        cpu[.epsr] |= Consts.epsrOF
        (cpu[f: 2], cpu[f: 3]) = (Float(1).bitPattern, Float(2).bitPattern)
        cpu.cycle(memory: &bus)
        #expect(cpu.psr(Consts.psrIT) && cpu.psr(Consts.psrDIM) && cpu[.fir] == 0x1000)
        #expect(cpu.adder.entry.single == (core == Asm.trap ? 0 : Float(3).bitPattern))
    }

    /// 240329-003 §7.4.2 reports a result exception on "the next" instruction. A store beside the
    /// instruction that causes it is not that; one owed before the pair is reported by the pair.
    @Test(arguments: [Asm.fst(10, 0, 0, size: 4), Asm.pstd(10, 0, 0)])
    func aPairDoesNotReportItsOwnResultException(store: UInt32) {
        let overflow = Asm.fp(0x20, 2, 2, 4, Asm.dual)
        var (cpu, bus) = machine([overflow, store, Asm.fnop | Asm.dual, store])
        cpu.mode = ModeSchedule(dual: true, pairsOwed: 1)
        cpu[.fsr] = Consts.fsrFTE
        cpu[f: 2] = Float.greatestFiniteMagnitude.bitPattern
        cpu.cycle(memory: &bus)
        #expect(cpu.pc == 0x1008 && !cpu.psr(Consts.psrFT), "the pair completes")
        cpu.cycle(memory: &bus)
        #expect(cpu.psr(Consts.psrFT) && cpu[.fsr] & Consts.fsrMO != 0 && cpu[.fir] == 0x1008)
    }

    /// 240875-001 §7.14: a trap "before or during" the access that ends a locked sequence sets IL.
    @Test func aFaultInTheClosingAccessKeepsTheSequenceOpen() {
        var (cpu, bus) = machine([Asm.stl(3, 0, 2), Asm.nop])
        bus.writeLittleLong(0x11000 | 0x67, at: 0x10000)
        bus.writeLittleLong(0x1000 | 0x67, at: 0x11004)
        bus.writeLittleLong(0x2000 | 0x27, at: 0x11008)      // present, writable, not dirty
        cpu[.dirbase] = 0x10001
        cpu[r: 2] = 0x2000
        (cpu.lockState, cpu.lockedAt) = (.unlocked, cpu.executed)
        step(&cpu, &bus, 1)
        #expect(cpu.psr(Consts.psrDAT) && cpu[.epsr] & Consts.epsrIL != 0)
    }

    /// Table 6-2 reserves DPC 15 of pfmam and pfmsm; pfam and pfsm have it.
    @Test func theReservedDualOperationTraps() {
        for (flags, traps) in [(Asm.ss, true), (Asm.piped, false)] {
            var (cpu, bus) = machine([Asm.fp(0x0F, 2, 3, 4, flags), Asm.nop])
            step(&cpu, &bus, 1)
            #expect(cpu.psr(Consts.psrIT) == traps)
        }
    }

    /// 240875-001 page 8-11: an unordered compare clears CC for pfgt and pfeq and sets it for
    /// pfle; otherwise pfgt and pfle agree. Traps are masked, so NaN operands get that far.
    @Test(arguments: [false, true]) func comparesFollowTheRBitOnlyWhenUnordered(wide: Bool) {
        let cases: [(Double, Double, gt: Bool, le: Bool, eq: Bool)] = [
            (2, 1, true, true, false), (1, 2, false, false, false), (1, 1, false, false, true),
            (.nan, 1, false, true, false), (1, .nan, false, true, false),
        ]
        for (a, b, gt, le, eq) in cases {
            for (operation, rBit, expected) in [(UInt32(0x34), UInt32(0), gt), (0x34, 0x80, le), (0x35, 0, eq)] {
                let word = Asm.fp(operation, 2, 4, 0, Asm.piped | (wide ? 0x100 : 0) | rBit)
                var (cpu, bus) = machine([word, Asm.nop])
                cpu.setPSR(Consts.psrCC, !expected)
                cpu.setFPair(2, wide ? a.bitPattern : UInt64(Float(a).bitPattern))
                cpu.setFPair(4, wide ? b.bitPattern : UInt64(Float(b).bitPattern))
                step(&cpu, &bus, 1)
                #expect(cpu.psr(Consts.psrCC) == expected, "\(a) \(b) op \(operation) R \(rBit)")
                #expect(cpu.adder.entry == PipeSlot())
            }
        }
    }

    /// 240874-001 Table 2.6, 240875-001 page 7-5: a pfld delivers the third one before it at that
    /// one's size, and LRP1:LRP0 give the size of the operand that is then last.
    @Test func theLoadPipeKeepsEachOperandsSize() {
        let sizes: [UInt32] = [4, 8, 16, 4, 4, 4]
        var (cpu, bus) = machine((0..<6).map { (index: Int) -> UInt32 in Asm.fld(0, 2, 8 + 4 * index, size: Int(sizes[index]), piped: true) })
        cpu[r: 2] = 0x2000
        for word in 0..<4 as Range<UInt32> { bus.writeLittleLong(word + 1, at: 0x2000 + word * 4) }
        for index in 0..<sizes.count {
            let target = 8 + 4 * index
            let old: [UInt32] = [91, 92, 93, 94]
            for k in 0..<4 { cpu[f: target + k] = old[k] }
            step(&cpu, &bus, 1)
            var expected = old
            if index < 3 { expected[0] = 0 } else { for k in 0..<Int(sizes[index - 3] / 4) { expected[k] = UInt32(k) + 1 } }
            for k in 0..<4 { #expect(cpu[f: target + k] == expected[k], "pfld \(index) word \(k)") }
            let last = index < 2 ? 4 : sizes[index - 2]
            let code: UInt32 = last == 4 ? 1 : last == 8 ? 2 : 3
            #expect((cpu[.fsr] >> 25) & 3 == code, "pfld \(index)")
        }
    }

    /// 240875-001 page 10-10: an inexact result is a result exception when TI is set, in either
    /// half of a dual operation.
    @Test(arguments: [false, true], [false, true]) func dualOperationsReportInexactResults(adder: Bool, trapInexact: Bool) {
        // m12tpm: fsrc1 x fsrc2, T + last multiplier result.
        var (cpu, bus) = machine([Asm.fp(0x0D, 2, 3, 4, Asm.ss | Asm.piped), Asm.fp(0x30, 0, 0, 6, Asm.ss)])
        cpu[.fsr] = Consts.fsrFTE | (trapInexact ? Consts.fsrTI : 0)
        let uneven: Float = 1 + Float.ulpOfOne
        if adder {
            cpu.t = DualOps.widenSingleSpecial(Float(1).bitPattern)
            cpu.multiplier.exit = .fresh(payload: UInt64(Float(0x1p-30).bitPattern), wide: false)
        } else {
            (cpu[f: 2], cpu[f: 3]) = (uneven.bitPattern, uneven.bitPattern)
        }
        step(&cpu, &bus, 2)
        #expect(cpu.psr(Consts.psrFT) == trapInexact)
        #expect((cpu[.fsr] & (adder ? Consts.fsrAI : Consts.fsrMI) != 0) == trapInexact)
        #expect(cpu[.fsr] & (adder ? Consts.fsrMI : Consts.fsrAI) == 0)
    }

    /// 240875-001 page 8-3: a source that is also fdest takes the value being stored in it.
    @Test(arguments: [false, true]) func aCompareSeesTheValueBeingStored(second: Bool) {
        let word = second ? Asm.fp(0x34, 5, 4, 4, Asm.piped) : Asm.fp(0x34, 4, 5, 4, Asm.piped)
        var (cpu, bus) = machine([word, Asm.nop])
        (cpu[f: 4], cpu[f: 5]) = (Float(second ? 9 : 1).bitPattern, Float(3).bitPattern)
        cpu.adder.exit = .fresh(payload: UInt64(Float(second ? 1 : 5).bitPattern), wide: false)
        step(&cpu, &bus, 1)
        #expect(cpu.psr(Consts.psrCC) && cpu[f: 4] == Float(second ? 1 : 5).bitPattern)
    }
}
