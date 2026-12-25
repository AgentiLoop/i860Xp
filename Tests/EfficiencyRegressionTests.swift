import Foundation
import Testing
@testable import i860Xp

struct EfficiencyRegressionTests {
    struct RecordingBus: i860XpBus {
        var addresses: [UInt32] = []
        var values: [UInt32] = []
        var widths: [Int] = []

        mutating func readByte(at address: UInt32) -> UInt8 { 0 }
        mutating func readWord(at address: UInt32) -> UInt16 { 0 }
        mutating func longRead(at address: UInt32) -> UInt32 { 0 }
        mutating func readBootByte(at address: UInt32) -> UInt8 { 0 }
        mutating func writeByte(_ value: UInt8, at address: UInt32) {
            addresses.append(address); values.append(UInt32(value)); widths.append(1)
        }
        mutating func writeWord(_ value: UInt16, at address: UInt32) {
            addresses.append(address); values.append(UInt32(value)); widths.append(2)
        }
        mutating func writeLong(_ value: UInt32, at address: UInt32) {
            addresses.append(address); values.append(value); widths.append(4)
        }
    }

    @Test func integerWritesPreserveZeroAndWrappedIndices() {
        var cpu = i860Xp()
        cpu.reset()
        for index in -64..<96 {
            cpu[r: index] = UInt32(index + 65)
            #expect(cpu[r: 0] == 0)
            #expect(cpu[r: index] == (index & 31 == 0 ? 0 : UInt32(index + 65)))
        }
    }
    @Test func fixedTablesPreserveWrappedReadsAndCopyIndependence() {
        var words = i860Xp.Bank32(X4(repeating: X8(repeating: UInt32(0))))
        for index in 0..<32 { words[index] = UInt32(index * 3) }
        let original = words
        for index in [Int.min, -65, -32, -1, 0, 31, 32, 65, Int.max] {
            #expect(words[index] == UInt32((index & 31) * 3))
            #expect(original.peek(index) == words[index])
        }
        words[-1] = .max
        #expect(original.peek(31) == 93)
        #expect(words.peek(31) == .max)

        var cache = WideFetchCache()
        func line(_ first: Int, _ value: (Int) -> UInt64) -> WideFetchCache.Line {
            func pair(_ k: Int) -> FetchedPair { FetchedPair(pair: value(first + k), address: UInt32((first + k) * 8)) }
            return (pair(0), pair(1), pair(2), pair(3))
        }
        for first in stride(from: 0, to: 2048, by: 4) {
            cache.insert(line(first) { UInt64($0) << 32 }, address: UInt32(first * 8), physical: UInt32(first * 8))
        }
        let saved = cache
        for index in 0..<2048 {
            let address = UInt32(index * 8)
            #expect(cache.lookup(address)?.pair == UInt64(index) << 32)
            #expect(saved.lookup(address)?.pair == cache.lookup(address)?.pair)
        }
        cache.insert(line(2044) { _ in .max }, address: 16376, physical: 16376, way: 3)
        #expect(saved.lookup(16376)?.pair == UInt64(2047) << 32)
        #expect(cache.lookup(16376)?.pair == .max)
        #expect(saved.storage.physical[511] == 16352)
    }

    @Test func stateComparisonDetectsScalarPipelineAndRegisterDifferences() {
        var original = i860Xp()
        original.reset()
        let changes: [(inout i860Xp) -> Void] = [
            { $0.pc &+= 4 }, { $0[.psr] ^= 1 }, { $0.firUnread.toggle() },
            { $0.mode.dual = true }, { $0.mode.pairsOwed = 1 }, { $0.notes.suppressed = true },
            { $0.kr = 1 }, { $0.ki = 1 }, { $0.t = 1 }, { $0.merge = 1 },
            { $0.adder.entry.value = 1 }, { $0.adder.middle.value = 1 }, { $0.adder.exit.value = 1 },
            { $0.multiplier.entry.value = 1 }, { $0.multiplier.middle.value = 1 }, { $0.multiplier.exit.value = 1 },
            { $0.loader.entry.low = 1 }, { $0.loader.middle.low = 1 }, { $0.loader.exit.low = 1 },
            { $0.graphics.value = 1 }, { $0.adder.entry.double.toggle() }, { $0.stopped.toggle() },
            { $0[r: 31] ^= 1 }, { $0[f: 31] ^= 1 }
        ]
        #expect(original.hasSameState(as: original))
        for change in changes {
            var changed = original
            change(&changed)
            #expect(!original.hasSameState(as: changed))
            #expect(!changed.hasSameState(as: original))
        }
        var changed = original
        changed.executed &+= 1
        changed.faultAddress = 123
        changed.wideCache = WideFetchCache()
        let pair = FetchedPair(pair: 123, address: 8)
        changed.wideCache!.insert((pair, pair, pair, pair), address: 8, physical: 8)
        changed.pageCache.insert(page: 0x11, flags: Consts.pagePresent, frame: 0x2000)
        #expect(original.hasSameState(as: changed))
    }



    @Test func emptyPixelMaskPreservesAccessSideEffects() {
        for mode in 0..<4 {
            var cpu = i860Xp()
            cpu.reset(interruptPin: false)
            cpu[.fsr] = 0
            cpu[.psr] = 0
            cpu[r: 2] = mode == 1 ? 0x2004 : 0x2000
            cpu.setFPair(4, .max)
            cpu.lockState = .unlocked
            if mode == 2 {
                cpu[.psr] = Consts.psrBW
                cpu[.db] = 0x2000
            }
            if mode == 3 { cpu[.dirbase] = Consts.dirbaseATE }
            var bus = RecordingBus()
            cpu.pixelStore(Asm.pstd(4, 0, 2), memory: &bus)
            #expect(bus.addresses.isEmpty)
            #expect(cpu.fPair(4) == .max)
            #expect(cpu.trapQueued == (mode != 0))
            #expect(cpu.psr(Consts.psrDAT) == (mode != 0))
            #expect(cpu.lockState == (mode == 0 ? .none : .unlocked))
            if mode == 3 { #expect(cpu.faultAddress == 0x2000) }
        }
    }

    @Test func everyPixelMaskPreservesBusWritesAndOrder() {
        let value: UInt64 = 0x8765_4321_FEDC_BA98
        for bigEndian in [false, true] {
            for pixelSize in 0..<4 {
                for indexMask in 0..<256 {
                    var cpu = i860Xp()
                    cpu.reset(interruptPin: false)
                    cpu[.fsr] = 0
                    cpu[.psr] = UInt32(pixelSize) << 22 | UInt32(indexMask) << 24
                    if bigEndian { cpu[.epsr] |= Consts.epsrBE }
                    cpu[r: 2] = 0x2000
                    cpu[f: 4] = UInt32(truncatingIfNeeded: value)
                    cpu[f: 5] = UInt32(value >> 32)
                    var bus = RecordingBus()
                    cpu.pixelStore(Asm.pstd(4, 0, 2), memory: &bus)

                    let pixelBytes = 1 << pixelSize
                    let enabled = (0..<8).filter { indexMask & (1 << ($0 / pixelBytes)) != 0 }
                    var expected = RecordingBus()
                    for half in 0..<2 {                      // a whole half goes as one long
                        let bytes = enabled.filter { $0 / 4 == half }
                        if bytes.count == 4 {
                            expected.writeLong(UInt32(truncatingIfNeeded: value >> (half * 32)), at: half == 0 ? 0x2004 : 0x2000)
                            continue
                        }
                        for index in bytes {
                            expected.writeByte(UInt8(truncatingIfNeeded: value >> (index * 8)),
                                               at: 0x2000 + UInt32(7 - index))
                        }
                    }
                    #expect(bus.addresses == expected.addresses)
                    #expect(bus.values == expected.values)
                    #expect(bus.widths == expected.widths)
                    let remaining = indexMask >> (8 / pixelBytes)
                    #expect(cpu[.psr] >> 24 == UInt32(remaining))
                }
            }
        }
    }
}
