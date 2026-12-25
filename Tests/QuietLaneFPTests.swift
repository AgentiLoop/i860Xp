import Testing
@testable import i860Xp

/// FP-escape words without the D bit run in the quiet lane. `run` takes the lane, `cycle`
/// always takes the general issue path, so the two must end every program in the same state:
/// random FP and integer words, with result traps on and off, rounding modes and a trap handler.
@Suite struct QuietLaneFPTests {
    @Test(arguments: [false, true]) func laneMatchesTheGeneralPath(trapsOn: Bool) {
        var random: UInt64 = trapsOn ? 0x860_F7E : 0x860_0FF
        func next() -> UInt32 {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: random >> 32)
        }
        for _ in 0..<200 {
            var program: [UInt32] = []
            for _ in 0..<24 {
                switch next() % 4 {
                case 0, 1: program.append(0x12 << 26 | next() & 0x03FF_FDFF)   // FP escape, D clear
                case 2: program.append(Asm.addui(Int(next() & 0xFF), Int(next() % 32), Int(next() % 32)))
                default: program.append(Asm.ixfr(Int(next() % 32), Int(next() % 32)))
                }
            }
            program += [Asm.br(-Int(program.count) - 1), Asm.nop]
            var (lane, bus) = machine(program)
            for index in 2..<32 { lane[f: index] = next() }
            lane[.fsr] = (trapsOn ? 0x20 : 0) | (next() & 0xC)       // FTE, RM
            // Handler: skip the trapping instruction and return.
            bus.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
            var (general, generalBus) = (lane, bus)

            lane.run(memory: &bus, instructions: 600)
            while general.executed < lane.executed { general.cycle(memory: &generalBus) }
            #expect(lane.hasSameState(as: general) && lane.executed == general.executed,
                    "program \(program.map { String($0, radix: 16) })")
        }
    }
}
