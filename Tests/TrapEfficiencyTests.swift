import Foundation
import Testing
@testable import i860Xp

/// 240875-001 §10.1, one step at a time.
private func referenceTrap(_ cpu: inout i860Xp, _ trapped: UInt32) {
    cpu.setPSR(Consts.psrPU, cpu.psr(Consts.psrU))
    cpu.setPSR(Consts.psrPIM, cpu.psr(Consts.psrIM))
    cpu.setPSR(Consts.psrU, false)
    cpu.setPSR(Consts.psrIM, false)
    cpu.setPSR(Consts.psrDIM, cpu.mode.dual)
    cpu.setPSR(Consts.psrDS, cpu.mode.dual ? cpu.mode.pairsOwed == 0 : cpu.mode.pairsOwed != 0)
    cpu.c[.epsr] &= ~UInt32(0x0C00_0000)
    if cpu.completion == .trappedInSlot { cpu.c[.epsr] |= 0x0400_0000 }
    if cpu.aiTrapped { cpu.c[.epsr] |= 0x0800_0000 }
    cpu.aiTrapped = false
    if !cpu.firUnread { cpu.c[0] = trapped }
    cpu.firUnread = true
    TrapUnit.releaseBusLock(&cpu)
    cpu.mode = ModeSchedule()
    cpu.pc = Consts.vectorAddress
}

struct TrapEfficiencyTests {
    @Test func trapEntryMatchesSequentialStatusUpdates() {
        var random: UInt32 = 0x86012345
        var original = i860Xp()
        original.reset(interruptPin: false)
        for index in 0..<65_536 {
            random = random &* 1664525 &+ 1013904223
            original[.psr] = UInt32(index) | (random & 0xFFFF0000)
            original[.dirbase] = random
            original[.epsr] = ~random
            original.completion = random & 1 != 0 ? .trappedInSlot : .trapped
            original.firUnread = random & 4 != 0
            original.mode = ModeSchedule(dual: random & 2 != 0, pairsOwed: UInt8(index % 3))
            original.lockState = index % 3 == 0 ? .none : index % 3 == 1 ? .locked : .unlocked
            var actual = original
            var expected = original
            actual.enterTrap(0x12345678)
            referenceTrap(&expected, 0x12345678)
            #expect(actual.hasSameState(as: expected))
            #expect(actual.lockState == expected.lockState)
            #expect(actual.lockedAt == expected.lockedAt)
            #expect(original[.psr] == UInt32(index) | (random & 0xFFFF0000))
        }
    }

    @inline(never) private func runTraps(_ cpu: inout i860Xp, reference: Bool) -> UInt64 {
        var checksum: UInt64 = 0
        for index in 0..<2_000_000 {
            cpu[.psr] = UInt32(truncatingIfNeeded: index &* 1664525)
            cpu.mode = ModeSchedule(dual: index & 2 != 0, pairsOwed: UInt8(index % 3))
            cpu.completion = index & 1 != 0 ? .trappedInSlot : .trapped
            cpu.firUnread = false
            if reference { referenceTrap(&cpu, UInt32(index)) }
            else { cpu.enterTrap(UInt32(index)) }
            checksum &+= UInt64(cpu[.psr]) &+ UInt64(cpu[.fir])
        }
        return checksum
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
    func trapEntryBenchmark() {
        var samples = [[Double](), [Double]()]
        var checksums: [UInt64] = [0, 0]
        for sample in 0..<5 {
            for variant in sample & 1 == 0 ? [0, 1] : [1, 0] {
                var cpu = i860Xp()
                let start = ProcessInfo.processInfo.systemUptime
                checksums[variant] = runTraps(&cpu, reference: variant == 0)
                samples[variant].append(ProcessInfo.processInfo.systemUptime - start)
            }
        }
        #expect(checksums[0] == checksums[1])
        for variant in 0..<2 {
            print("i860 trap reference=\(variant == 0): median \(samples[variant].sorted()[2]) seconds; checksum \(checksums[variant]); samples \(samples[variant])")
        }
    }
}
