import Foundation
import Testing
@testable import i860Xp

struct ResultExceptionEfficiencyTests {
    private func status(_ bits: Int) -> ResultFlags {
        var result = ResultFlags()
        result.overflow = bits & 1 != 0
        result.underflow = bits & 2 != 0
        result.inexact = bits & 4 != 0
        return result
    }

    @Test func deferredExceptionsRespectMasksAndOverlap() {
        for adder in 0..<8 {
            for multiplier in 0..<8 {
                for flags in 0..<8 {
                    for overlap in [false, true] {
                        var cpu = i860Xp()
                        cpu.c[4] = 0xA5C00000 | UInt32(flags & 3)
                        if flags & 4 != 0 { cpu.c[4] |= Consts.fsrFTE }
                        let originalFSR = cpu.c[4]
                        cpu.adderFlags = status(adder)
                        cpu.multFlags = status(multiplier)
                        cpu.owedReg = 4
                        cpu.owedWide = true
                        cpu.adder.exit.set(double: 0x123456789ABCDEF0)
                        cpu.multiplier.exit.set(single: 0x87654321)
                        let originalA = cpu.adder.exit, originalM = cpu.multiplier.exit
                        let reportable = (adder | multiplier) & 1 != 0
                            || ((adder | multiplier) & 2 != 0 && flags & 1 == 0)
                            || ((adder | multiplier) & 4 != 0 && flags & 2 != 0)
                        let trapped = overlap && flags & 4 != 0 && reportable
                        let destination = overlap ? 5..<6 : 6..<7
                        #expect(cpu.resultExceptionTaken(overlapping: destination) == trapped)
                        #expect(cpu.trapQueued == trapped)
                        #expect(cpu.psr(Consts.psrFT) == trapped)
                        #expect(cpu.adder.exit == originalA && cpu.multiplier.exit == originalM)
                        if !overlap {
                            #expect(cpu.adderFlags == status(adder))
                            #expect(cpu.multFlags == status(multiplier))
                        } else {
                            #expect(cpu.adderFlags.nothingRaised && cpu.multFlags.nothingRaised)
                        }
                        var expectedFSR = originalFSR
                        if trapped {
                            expectedFSR &= ~(Consts.fsrAO | Consts.fsrAU | Consts.fsrAI
                                | Consts.fsrMO | Consts.fsrMU | Consts.fsrMI | Consts.fsrRR)
                            if adder & 1 != 0 { expectedFSR |= Consts.fsrAO }
                            if adder & 2 != 0 { expectedFSR |= Consts.fsrAU }
                            if adder & 4 != 0 { expectedFSR |= Consts.fsrAI }
                            if multiplier & 1 != 0 { expectedFSR |= Consts.fsrMO }
                            if multiplier & 2 != 0 { expectedFSR |= Consts.fsrMU }
                            if multiplier & 4 != 0 { expectedFSR |= Consts.fsrMI }
                            expectedFSR |= 4 << Consts.fsrRRShift
                        }
                        #expect(cpu.c[4] == expectedFSR)
                    }
                }
            }
        }
    }

    @inline(never) private func report(_ cpu: inout i860Xp) -> Bool {
        cpu.resultExceptionTaken()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
    func maskedResultExceptionBenchmark() {
        var samples: [Double] = []
        var checksum: UInt64 = 0
        for _ in 0..<5 {
            var cpu = i860Xp()
            let start = ProcessInfo.processInfo.systemUptime
            for index in 0..<5_000_000 {
                cpu.adderFlags = status(index & 7)
                cpu.multFlags = status((index >> 3) & 7)
                cpu.c[4] = UInt32(index & 3)
                if report(&cpu) { checksum &+= 1 }
                checksum &+= UInt64(cpu.c[4])
            }
            samples.append(ProcessInfo.processInfo.systemUptime - start)
            #expect(cpu.adderFlags.nothingRaised && cpu.multFlags.nothingRaised)
        }
        print("i860 masked result exceptions: median \(samples.sorted()[2]) seconds; checksum \(checksum); samples \(samples)")
        #expect(checksum == 37_500_000)
    }
}
