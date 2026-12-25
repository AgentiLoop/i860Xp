import Testing
@testable import i860Xp

/// The quiet lane has its own flat decoder (Dispatcher.runQuiet). For every opcode the lane
/// admits, it must leave exactly the state the general decoder leaves.
@Suite struct QuietDecoderTests {
    @Test func flatDecoderMatchesTheGeneralOne() {
        var random: UInt64 = 0x860_0D1F
        func next() -> UInt32 {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: random >> 32)
        }
        let admitted = (0..<64 as Range<UInt32>).filter { QuietLane.classify($0 << 26) & 1 != 0 }
        #expect(admitted.count == 45)
        let covered = admitted + [0x02, 0x08, 0x09, 0x0A, 0x0B, 0x0F, 0x18, 0x19]
        for opcode in covered {
            for _ in 0..<60 {
                var (cpu, bus) = machine([Asm.nop, Asm.nop, Asm.nop, Asm.nop])
                for index in 1..<32 { cpu[r: index] = next() & (index < 8 ? 0x000F_FFFC : .max) }
                cpu[.psr] = next() & 0x0000_000C   // CC and LCC
                cpu.pc = 0x1000 | next() & 4
                let word = opcode << 26 | next() & 0x03FF_FFFF
                var (general, generalBus) = (cpu, bus)
                Dispatcher.runWord(&general, word, memory: &generalBus)
                Dispatcher.runQuiet(&cpu, word, memory: &bus)
                #expect(cpu.hasSameState(as: general) && cpu.executed == general.executed,
                        "opcode 0x\(String(opcode, radix: 16)) word 0x\(String(word, radix: 16))")
                #expect(bus.ram == generalBus.ram)
            }
        }
    }
}
