import Testing
@testable import i860Xp

struct FetchBoundaryEvidenceTests {
    struct RecordingBus: i860XpBus {
        var reads: [UInt32] = []
        var bootReads: [UInt32] = []
        var interruptRequest = false
        var needsAttention = false
        mutating func readByte(at address: UInt32) -> UInt8 { 0 }
        mutating func readWord(at address: UInt32) -> UInt16 { 0 }
        mutating func longRead(at address: UInt32) -> UInt32 {
            reads.append(address)
            return address & 4 == 0 ? 0x1122_3344 : 0x5566_7788
        }
        mutating func readBootByte(at address: UInt32) -> UInt8 {
            bootReads.append(address)
            return UInt8(address & 7) + 1
        }
        mutating func writeByte(_ value: UInt8, at address: UInt32) {}
        mutating func writeWord(_ value: UInt16, at address: UInt32) {}
        mutating func writeLong(_ value: UInt32, at address: UInt32) {}
    }

    // Adapter contract only: this does not independently establish physical board wiring.
    @Test(arguments: [UInt32(0), 4, 0xFFFF_FFF8, 0xFFFF_FFFC])
    func normalPacketAccessOrder(address: UInt32) {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        var bus = RecordingBus()
        #expect(Fetcher.pair(&cpu, at: address, memory: &bus) == 0x1122_3344_5566_7788)
        let base = address & ~7
        #expect(bus.reads.prefix(2) == [base, base + 4] && Set(bus.reads) == Set((0..<8).map { base & ~31 + $0 * 4 }))
        #expect(bus.bootReads.isEmpty)
    }

    // 240330-002 §3.3.5: CS8 serial byte accesses; packet ordering remains adapter policy.
    @Test func serialPacketUsesEightAscendingAddresses() {
        var cpu = i860Xp()
        cpu.reset()
        var bus = RecordingBus()
        #expect(Fetcher.pair(&cpu, at: 0xFFFF_FFFC, memory: &bus) == 0x0807_0605_0403_0201)
        #expect(Array(bus.bootReads.prefix(8)) == (UInt32(0)..<8).map { 0xFFFF_FFF8 + $0 } && bus.bootReads.count == 32)
        #expect(bus.reads.isEmpty)
    }

    // 240329-003 §7.5, p. 7-8: instruction protection is checked on an I-cache miss.
    @Test func cachedInstructionDoesNotRepeatProtectionCheck() {
        var (cpu, bus) = machine([])
        bus.writeLittleLong(0x11000 | 0x23, at: 0x10000)
        bus.writeLittleLong(0x20000 | 0x23, at: 0x11004)
        bus.load([Asm.nop, Asm.nop], at: 0x20000)
        cpu[.dirbase] = 0x10001
        #expect(Fetcher.fetchWord(&cpu, at: 0x1000, memory: &bus) == Asm.nop)
        cpu[.psr] |= Consts.psrU
        #expect(Fetcher.fetchWord(&cpu, at: 0x1004, memory: &bus) == Asm.nop)
        #expect(!cpu.trapQueued)
        cpu.flushFetchCache()
        #expect(Fetcher.fetchWord(&cpu, at: 0x1004, memory: &bus) == nil)
        cpu.pc = 0x1004
        cpu.cycle(memory: &bus)
        #expect(cpu[.psr] & Consts.psrIAT != 0 && cpu[.fir] == 0x1004)
        #expect(Fetcher.cachedLine(&cpu, at: 0x1004) == nil)
    }
}
