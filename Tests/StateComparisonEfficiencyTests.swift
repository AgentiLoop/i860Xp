import Darwin
import Foundation
import Testing
@testable import i860Xp

struct StateComparisonEfficiencyTests {
    @inline(never) private func compare(_ left: i860Xp.Bank32, _ right: i860Xp.Bank32,
                                        bulk: Bool) -> Bool {
        if bulk {
            return withUnsafeBytes(of: left.backing) { lhs in
                withUnsafeBytes(of: right.backing) { rhs in
                    memcmp(lhs.baseAddress!, rhs.baseAddress!, lhs.count) == 0
                }
            }
        }
        return left.sameBits(as: right)
    }

    @Test func comparisonDetectsEveryRegisterByte() {
        let original = i860Xp.Bank32(X4(repeating: X8(repeating: UInt32(0))))
        #expect(original.sameBits(as: original))
        for index in 0..<32 {
            for bit in 0..<32 {
                var changed = original
                changed[index] = UInt32(1) << bit
                #expect(!original.sameBits(as: changed))
                #expect(!changed.sameBits(as: original))
                #expect(!compare(original, changed, bulk: true))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
    func registerComparisonBenchmark() {
        var samples = [[Double](), [Double]()]
        var checksums = [0, 0]
        for sample in 0..<5 {
            for variant in sample & 1 == 0 ? [0, 1] : [1, 0] {
                var left = i860Xp.Bank32(X4(repeating: X8(repeating: UInt32(0))))
                var right = left
                var checksum = 0
                let start = ProcessInfo.processInfo.systemUptime
                for index in 0..<2_000_000 {
                    left[31] = UInt32(index)
                    right[31] = UInt32(index & ~1)
                    if compare(left, right, bulk: variant == 1) { checksum += 1 }
                }
                samples[variant].append(ProcessInfo.processInfo.systemUptime - start)
                checksums[variant] = checksum
            }
        }
        #expect(checksums == [1_000_000, 1_000_000])
        for variant in 0..<2 {
            print("i860 register comparison bulk=\(variant == 1): median \(samples[variant].sorted()[2]) seconds; checksum \(checksums[variant]); samples \(samples[variant])")
        }
    }
}
