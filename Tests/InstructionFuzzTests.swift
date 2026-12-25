import Testing
@testable import i860Xp

/// A different kind of check from the rest of this suite: instead of asking whether one
/// instruction does what the manual says, it asks whether *any* thirty-two bit word can
/// put the processor somewhere it should never be.
///
/// Every word is an instruction as far as the decoder is concerned — the five reserved
/// encodings trap and the rest execute — so the whole space is reachable by a program
/// that jumps into data, which is exactly what a misbehaving kernel does. The
/// invariants are the ones the manual states unconditionally: r0 reads zero, f0 and f1
/// read zero, and nothing but `reset` halts the processor.
///
/// The sequence is deterministic, so a failure is reproducible from its seed.
@Suite struct InstructionFuzzTests {

    /// xorshift64*, which is enough randomness for this and needs no library.
    struct Source {
        var state: UInt64
        mutating func next() -> UInt32 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            return UInt32(truncatingIfNeeded: state &* 0x2545_F491_4F6C_DD1D >> 32)
        }
    }

    @Test func noWordBreaksTheInvariants() {
        var source = Source(state: 0x8BAD_F00D_CAFE_1860)
        var cpu = i860Xp()
        cpu.reset()
        cpu[.dirbase] = 0
        var bus = TestBus()
        for round in 0..<40_000 {
            let word = source.next()
            bus.load([word, Asm.nop], at: 0x1000)
            cpu.pc = 0x1000
            // Out of the trap handler and back to a known mode every few rounds, so
            // the run does not spend itself inside one trap.
            if round % 5 == 0 {
                cpu[.psr] = source.next() & 0x0000_C03F      // CC, LCC, IM, U, BR, BW
                cpu[.fsr] = source.next() & 0x0000_01EF
                for register in 1..<8 { cpu[r: register] = source.next() }
                for register in 2..<8 { cpu[f: register] = source.next() }
            }
            cpu.cycle(memory: &bus)

            #expect(cpu[r: 0] == 0, "r0 after 0x\(String(word, radix: 16))")
            #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0, "f0/f1 after 0x\(String(word, radix: 16))")
            #expect(!cpu.stopped, "halted by 0x\(String(word, radix: 16))")
        }
    }

    /// The harder shape: memory filled with noise, the processor started in the middle
    /// of it, and a thousand cycles let run. Branches go wherever their bits say,
    /// delay slots run real instructions, dual-instruction mode comes and goes, traps
    /// are taken and returned from — all of it in combination, which one instruction
    /// at a time never reaches.
    @Test func aProcessorLoosedInNoiseStaysWithinItself() {
        for seed in UInt64(1)...24 {
            var source = Source(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
            var bus = TestBus()
            for index in stride(from: 0, to: 1 << 18, by: 4) {
                withUnsafeBytes(of: source.next().bigEndian) { bus.ram.replaceSubrange(index..<index + 4, with: $0) }
            }
            var cpu = i860Xp()
            cpu.reset()
            cpu[.dirbase] = 0
            // Both byte orders, and sometimes with interrupts enabled so the trap
            // path runs too.
            if seed & 1 == 0 { cpu[.epsr] = cpu[.epsr] | 0x0080_0000 }
            if seed & 2 == 0 { cpu[.psr] = 1 << 4 }
            bus.interruptRequest = seed & 4 == 0
            cpu.pc = (source.next() & 0x3_FFF8) | 0x1_0000
            for register in 1..<32 { cpu[r: register] = source.next() }
            for register in 2..<32 { cpu[f: register] = source.next() }

            for cycle in 0..<1_000 {
                cpu.cycle(memory: &bus)
                #expect(cpu[r: 0] == 0, "seed \(seed) cycle \(cycle)")
                #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0, "seed \(seed) cycle \(cycle)")
                #expect(!cpu.stopped, "seed \(seed) cycle \(cycle)")
                // The trap handler is at the trap address and nowhere else: a trap
                // must not leave the processor at an address no instruction set.
                #expect(cpu.pc & 3 == 0, "seed \(seed) cycle \(cycle): pc 0x\(String(cpu.pc, radix: 16))")
            }
        }
    }

    /// With translation on and a directory base pointing into ordinary memory, the
    /// walk reads whatever is there and must still not escape its invariants.
    @Test func randomPageTablesAreSurvivable() {
        var source = Source(state: 0xFEED_FACE_0000_1860)
        var cpu = i860Xp()
        cpu.reset()
        var bus = TestBus()
        for index in 0..<(1 << 16) { bus.ram[index] = UInt8(truncatingIfNeeded: source.next()) }
        cpu[.dirbase] = 0x0000_1001                      // ATE set, a directory at 0x1000
        for _ in 0..<5_000 {
            let word = source.next()
            bus.load([word, Asm.nop], at: 0x2000)
            cpu.pc = 0x2000
            cpu.cycle(memory: &bus)
            #expect(cpu[r: 0] == 0)
            #expect(!cpu.stopped)
        }
    }
}
