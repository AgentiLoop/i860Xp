import Testing
@testable import i860Xp

struct DualSourceExceptionTests {
    @Test(arguments: [0, 1, 2], [Asm.ss, Asm.sd, Asm.dd])
    func exceptionalSpecialOperand(register: Int, precision: UInt32) {
        for enabled in [false, true] {
            // Subnormal, infinity, quiet NaN, signaling NaN.
            for kind in 0..<4 {
                var cpu = i860Xp()
                cpu.reset(interruptPin: false)
                cpu.c[4] = enabled ? Consts.fsrFTE : 0
                let wide = register == 2 ? precision != Asm.ss : precision == Asm.dd
                let singles: [UInt32] = [1, 0x7F80_0000, 0x7FC0_0001, 0x7F80_0001]
                let doubles: [UInt64] = [1, 0x7FF0_0000_0000_0000, 0x7FF8_0000_0000_0001, 0x7FF0_0000_0000_0001]
                let bits = wide ? doubles[kind] : DualOps.widenSingleSpecial(singles[kind])
                switch register {
                case 0: cpu.kr = bits
                case 1: cpu.ki = bits
                default: cpu.t = bits
                }
                cpu.setFPair(8, Double(42).bitPattern)
                let before = cpu
                let route: UInt32 = register == 1 ? 7 : 3
                cpu.dualOperation(Asm.fp(route, 0, 0, 8, precision | Asm.piped))
                #expect(cpu.c[4] & Consts.fsrSE != 0)
                #expect(cpu.trapQueued == enabled)
                #expect((cpu.c[1] & Consts.psrFT != 0) == enabled)
                if enabled {
                    #expect(cpu.kr == before.kr && cpu.ki == before.ki && cpu.t == before.t)
                    #expect(cpu.multiplier.entry == before.multiplier.entry && cpu.multiplier.middle == before.multiplier.middle && cpu.multiplier.exit == before.multiplier.exit)
                    #expect(cpu.adder.entry == before.adder.entry && cpu.adder.middle == before.adder.middle && cpu.adder.exit == before.adder.exit)
                    #expect(cpu.fPair(8) == Double(42).bitPattern)
                    #expect(cpu.multiplier.depth == before.multiplier.depth)
                }
            }
        }
    }

    @Test func constantLoadIsNotAnArithmeticSource() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.c[4] = Consts.fsrFTE | Consts.fsrSE
        cpu[f: 2] = 0x7FC0_0001
        // r2apt reads old KR and T; fsrc1 is only loaded into KR.
        cpu.dualOperation(Asm.fp(3, 2, 0, 8, Asm.ss | Asm.piped))
        #expect(!cpu.trapQueued)
        #expect(cpu.c[4] & Consts.fsrSE == 0)
        #expect(cpu.kr == DualOps.widenSingleSpecial(0x7FC0_0001))
    }

    @Test(arguments: [false, true])
    func bypassChecksForwardedOperand(invalid: Bool) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.c[4] = Consts.fsrFTE
        cpu[f: 4] = invalid ? Float(1).bitPattern : 0x7FC0_0001
        cpu.adder.exit = i860Xp.makeLatch(false, 0, invalid ? Float.nan : 1)
        cpu.dualOperation(Asm.fp(0, 0, 4, 4, Asm.ss | Asm.piped))
        #expect(cpu.trapQueued == invalid)
        #expect((cpu.c[4] & Consts.fsrSE != 0) == invalid)
    }

    @Test(arguments: [false, true])
    func multiplierFeedbackIsChecked(fromAdder: Bool) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.c[4] = Consts.fsrFTE
        cpu.multiplier.exit = i860Xp.makeLatch(false, 0, .infinity)
        let before = cpu
        cpu.dualOperation(Asm.fp(0, 0, 0, 8, Asm.ss | (fromAdder ? Asm.piped : 0)))
        #expect(cpu.trapQueued)
        #expect(cpu.c[4] & Consts.fsrSE != 0)
        #expect(cpu.multiplier.exit == before.multiplier.exit && cpu.adder.entry == before.adder.entry)
    }

    @Test func specialOperandFaultReachesInstructionTrap() {
        let instruction = Asm.fp(3, 0, 0, 0, Asm.ss | Asm.piped)
        var (cpu, bus) = machine([instruction, Asm.nop])
        cpu.c[4] = Consts.fsrFTE
        cpu.kr = .max
        cpu.cycle(memory: &bus)
        #expect(cpu.c[1] & Consts.psrFT != 0)
        #expect(cpu.c[4] & Consts.fsrSE != 0)
        #expect(cpu.kr == UInt64.max)
        #expect(cpu.multiplier.depth == 0)
        #expect(cpu.pc != 0x1008)
    }
}
