import Foundation
import Testing
@testable import i860Xp

struct ResetEfficiencyTests {
    @Test func resetRestoresEveryRegisterWithoutChangingSnapshots() {
        for interruptPin in [false, true] {
            var reference = i860Xp()
            reference.reset(interruptPin: interruptPin)
            var cpu = reference
            for index in 1..<32 { cpu[r: index] = UInt32(index) }
            for index in 2..<32 { cpu[f: index] = .max }
            let snapshot = cpu
            cpu.reset(interruptPin: interruptPin)
            for index in 0..<32 {
                #expect(cpu[r: index] == reference[r: index])
                #expect(cpu[f: index] == 0)
                #expect(snapshot[r: index] == UInt32(index))
                #expect(snapshot[f: index] == (index < 2 ? 0 : .max))
            }
            #expect(cpu[.dirbase] == (interruptPin ? Consts.dirbaseCS8 : 0))
            cpu[r: 31] = 123
            var another = i860Xp()
            another.reset(interruptPin: interruptPin)
            #expect(another[r: 31] == reference[r: 31])
            #expect(cpu[r: 31] == 123)
        }
    }

    @inline(never) private func reset(_ cpu: inout i860Xp, pin: Bool) {
        cpu.reset(interruptPin: pin)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
    func resetBenchmark() {
        var samples: [Double] = []
        var checksum: UInt64 = 0
        var cpu = i860Xp()
        var reference = i860Xp()
        reference.reset(interruptPin: false)
        var expected: UInt64 = 0
        for index in 0..<500_000 {
            expected &+= UInt64(reference[r: index & 31]) &+ UInt64(index & 1 == 0 ? Consts.dirbaseCS8 : 0)
        }
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            var sum: UInt64 = 0
            for index in 0..<500_000 {
                cpu[r: 31] = UInt32(index)
                reset(&cpu, pin: index & 1 == 0)
                sum &+= UInt64(cpu[r: index & 31]) &+ UInt64(cpu[.dirbase])
            }
            samples.append(ProcessInfo.processInfo.systemUptime - start)
            checksum = sum
        }
        print("i860 reset: median \(samples.sorted()[3]) seconds; checksum \(checksum); samples \(samples)")
        #expect(checksum == expected)
    }
}
