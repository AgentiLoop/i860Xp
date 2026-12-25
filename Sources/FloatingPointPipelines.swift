// Floating-point pipeline movement: adder and multiplier advance (with the 2/3-stage
// multiplier depth), scalar flushes, ARP/MRP, restored-status publication and the graphics stage.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 6 (adder, multiplier, load and graphics pipelines; section 6.2.4); section 7.9
//   (pipeline state restored by a trap handler); Figure 3-5.
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  pipelined form: fdest takes the result of the final stage, every stage moves on by one, and the first stage takes the new operands.
//   Chapter 6  depths: adder 3, multiplier 3 (single) or 2 (double), graphics 1, load 3.
//   Chapter 3, Figure 3-5  fsr LRP, IRP, MRP, ARP (bits 26-29) give each last stage's precision
//             and cannot be changed by software.
//   §6.2.4    scalar operations empty their unit (drain).
//   §7.9      the graphics pipe has one stage; its other state is PM, IRP and MERGE.
//   §7.9.4    restored result status surfaces at the last stage (exposeReloadedFlags).

/// The adder's three stages. A result enters at `entry` and leaves from `exit` three issues later.
@usableFromInline struct AdderPipe: Sendable, Equatable {
    @usableFromInline var entry = PipeSlot(), middle = PipeSlot(), exit = PipeSlot()

    @inlinable init() {}

    /// Every stage moves one place toward the exit; `result` takes the entry stage.
    @inlinable @inline(__always) mutating func advance(taking result: PipeSlot) {
        (exit, middle) = (middle, entry)
        entry.load(result)
    }

    /// A scalar operation empties the pipe and leaves only its own result, at the exit.
    @inlinable @inline(__always) mutating func drain(leaving result: PipeSlot) {
        (entry, middle, exit) = (PipeSlot(), PipeSlot(), result)
    }
}

/// The multiplier: two stages for double sources, three otherwise. `depth` is the length the
/// last operation established (0 until one has run); a result retires from `exit` or `middle`.
@usableFromInline struct MultiplierPipe: Sendable, Equatable {
    @usableFromInline var entry = PipeSlot(), middle = PipeSlot(), exit = PipeSlot()
    @usableFromInline var depth = 0

    @inlinable init() {}

    /// The stage that retires next for an operation of `stages`; an established depth wins.
    @inlinable @inline(__always) func output(assuming stages: Int) -> PipeSlot {
        (depth == 0 ? stages : depth) == 3 ? exit : middle
    }

    /// Moving from two stages to three inserts an empty third stage instead of the old middle.
    @inlinable @inline(__always) mutating func advance(taking result: PipeSlot, stages: Int) {
        if stages == 3 { exit = depth == 2 ? PipeSlot() : middle }
        middle = entry
        entry.load(result)
        depth = stages
    }

    @inlinable @inline(__always) mutating func drain(leaving result: PipeSlot, stages: Int) {
        depth = stages
        entry = PipeSlot()
        (middle, exit) = stages == 3 ? (PipeSlot(), result) : (result, PipeSlot())
    }
}

/// An operand in the load pipeline: one, two or four 32-bit words, least significant first.
@usableFromInline struct LoadedOperand: Sendable, Equatable {
    @usableFromInline var low: UInt64 = 0, high: UInt64 = 0
    @usableFromInline var words = 1

    @inlinable init(words: Int = 1) { self.words = words }

    @inlinable subscript(word: Int) -> UInt32 {
        get { UInt32(truncatingIfNeeded: (word < 2 ? low : high) >> (32 * UInt64(word & 1))) }
        set {
            let bits = UInt64(newValue) << (32 * UInt64(word & 1))
            if word < 2 { low |= bits } else { high |= bits }
        }
    }

    /// fsr LRP1:LRP0 for this operand (240874-001 Table 2.6): 01 four bytes, 10 eight, 11 sixteen.
    @inlinable var sizeCode: UInt32 {
        switch words {
        case 1: Consts.fsrLRP0
        case 2: Consts.fsrLRP
        default: Consts.fsrLRP | Consts.fsrLRP0
        }
    }
}

/// The three pipelined-load stages. "A pfld returns the data from the address calculated by" the
/// pfld three before it (240875-001 page 7-5), at that load's size.
@usableFromInline struct LoadPipe: Sendable, Equatable {
    @usableFromInline var entry = LoadedOperand(), middle = LoadedOperand(), exit = LoadedOperand()

    @inlinable init() {}

    /// Moves every operand on by one stage and hands over the one that leaves.
    @inlinable mutating func push(_ operand: LoadedOperand) -> LoadedOperand {
        let leaving = exit
        exit = middle
        middle = entry
        entry = operand
        return leaving
    }
}

@usableFromInline enum FPPipes {

    /// Which unit a retiring stage belongs to: decides the fsr fields its restored status lands in.
    @usableFromInline enum Unit {
        case adder, multiplier

        @inlinable var restoreMask: UInt32 { self == .adder ? 0x01C1_E000 : 0x0000_1E00 }
        @inlinable var inexactBit: UInt32 { self == .adder ? Consts.fsrAI : Consts.fsrMI }
        @inlinable var precisionBit: UInt32 { self == .adder ? Consts.fsrARP : Consts.fsrMRP }
    }

    @inlinable @inline(__always) static func flag(_ cpu: inout i860Xp, _ bit: UInt32, _ on: Bool) {
        cpu.c[.fsr] = on ? cpu.c[.fsr] | bit : cpu.c[.fsr] & ~bit
    }

    /// Writes a stage to fN at the stage's own precision.
    @inlinable @inline(__always) static func setF(_ cpu: inout i860Xp, _ index: Int, from slot: PipeSlot) {
        if slot.double { cpu.setFPair(index, slot.value) } else { cpu.setFS(index, slot.single) }
    }

    /// §3.8: ARP, MRP and IRP each give "the precision of the last-stage result in the
    /// corresponding pipeline", so every change to a pipeline ends here.
    @inlinable @inline(__always) static func tellPrecision(_ cpu: inout i860Xp, _ bit: UInt32, of last: PipeSlot) {
        flag(&cpu, bit, last.double)
    }

    // MARK: adder

    @inlinable @inline(__always) static func stepAdder(_ cpu: inout i860Xp, _ result: PipeSlot) {
        cpu.adder.advance(taking: result)
        tellPrecision(&cpu, Unit.adder.precisionBit, of: cpu.adder.exit)
        exposeReloadedFlags(&cpu, cpu.adder.exit, adder: true)
    }

    @inlinable @inline(__always) static func finishAdderScalar(_ cpu: inout i860Xp, _ result: PipeSlot) {
        cpu.adder.drain(leaving: result)
        tellPrecision(&cpu, Unit.adder.precisionBit, of: result)
    }

    // MARK: multiplier

    /// The stage that retires next: the third of a three-stage pipe, the second of two. An
    /// established depth wins.
    @inlinable static func multiplierOutput(_ cpu: inout i860Xp, stages: Int) -> PipeSlot {
        cpu.multiplier.output(assuming: stages)
    }

    @inlinable @inline(__always) static func advanceMultiplier(_ cpu: inout i860Xp, _ result: PipeSlot, stages: Int) {
        cpu.multiplier.advance(taking: result, stages: stages)
        let last = multiplierOutput(&cpu, stages: stages)
        tellPrecision(&cpu, Unit.multiplier.precisionBit, of: last)
        exposeReloadedFlags(&cpu, last, adder: false)
    }

    @inlinable @inline(__always) static func scalarMultiplier(_ cpu: inout i860Xp, _ result: PipeSlot, stages: Int) {
        cpu.multiplier.drain(leaving: result, stages: stages)
        tellPrecision(&cpu, Unit.multiplier.precisionBit, of: result)
    }

    // MARK: load

    /// A pfld: its operand enters, the one that leaves goes to fdest at its own size, and LRP
    /// describes what is then the last stage, as ARP and MRP do for their pipelines.
    @inlinable static func stepLoad(_ cpu: inout i860Xp, _ operand: LoadedOperand, into target: Int) {
        let leaving = cpu.loader.push(operand)
        cpu.c[.fsr] = cpu.c[.fsr] & ~(Consts.fsrLRP | Consts.fsrLRP0) | cpu.loader.exit.sizeCode
        for word in 0..<leaving.words where target + word < 32 { cpu.setFS(target + word, leaving[word]) }
    }

    // MARK: restored status

    /// A stage carrying software-restored status copies it into its unit's fsr fields on retiring;
    /// a restored inexact also sets the sticky bit 7.
    @inlinable static func exposeReloadedFlags(_ cpu: inout i860Xp, _ slot: PipeSlot, adder: Bool) {
        guard let restored = slot.reloadedFlags else { return }
        let unit: Unit = adder ? .adder : .multiplier
        cpu.c[.fsr] = cpu.c[.fsr] & ~unit.restoreMask | restored & unit.restoreMask
        if restored & unit.inexactBit != 0 { cpu.c[.fsr] |= 1 << 7 }
    }

    // MARK: graphics (one stage)

    /// §6.6: a scalar graphics result goes to fdest; a pipelined one waits in the stage while the
    /// result it displaces goes there. Either way the stage now holds `result`.
    @inlinable @inline(__always) static func finishGraphics(_ cpu: inout i860Xp, _ opword: UInt32, _ result: PipeSlot) {
        setF(&cpu, InstructionWord(opword).destination, from: opword & 0x400 != 0 ? cpu.graphics : result)
        holdGraphics(&cpu, result)
    }

    @inlinable @inline(__always) static func holdGraphics(_ cpu: inout i860Xp, _ result: PipeSlot) {
        cpu.graphics = result
        tellPrecision(&cpu, Consts.fsrIRP, of: result)
    }

    @inlinable @inline(__always) static func pixelResult(_ cpu: inout i860Xp, _ opword: UInt32, _ result: UInt64) {
        finishGraphics(&cpu, opword, .fresh(payload: result, wide: true))
    }

    // MARK: forwarding

    /// §6.2.3: "If fdest is the same as fsrc1 or fsrc2, the value being stored in fdest is used
    /// as the input operand." f0 and f1 read as zero whatever is stored in them (§3.2).
    @inlinable @inline(__always) static func forwards(_ target: Int, to source: Int) -> Bool { source == target && target > 1 }
}
