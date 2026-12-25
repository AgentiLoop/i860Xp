import Testing
@testable import i860Xp

struct InstructionFetchRewriteTests {
    @Test func cachedPacketSurvivesWritesUntilInvalidation() {
        var (cpu, bus) = machine([Asm.nop, Asm.trap])
        #expect(cpu.instruction(at: 0x1000, memory: &bus) == Asm.nop)
        bus.load([Asm.trap, Asm.nop], at: 0x1000)
        #expect(cpu.instruction(at: 0x1004, memory: &bus) == Asm.trap)
        cpu.flushFetchCache()
        #expect(cpu.instruction(at: 0x1000, memory: &bus) == Asm.trap)
        #expect(cpu.instruction(at: 0x1004, memory: &bus) == Asm.nop)
    }

    @Test func collidingPacketsNeverReturnAnotherAddress() {
        var (cpu, bus) = machine([])
        for index in 0..<4 {
            bus.load([UInt32(index + 1), UInt32(index + 11)], at: 0x1000 + UInt32(index) * 4096)
        }
        for index in [0, 1, 0, 2, 1, 3, 0, 3] {
            let address = 0x1000 + UInt32(index) * 4096
            #expect(cpu.instruction(at: address, memory: &bus) == UInt32(index + 1))
            #expect(cpu.instruction(at: address + 4, memory: &bus) == UInt32(index + 11))
        }
    }

    @Test func bootBytesOccupyTheirAddressedLanes() {
        var cpu = i860Xp()
        cpu.reset()
        var bus = TestBus()
        for index in 0..<8 { bus.boot[index] = UInt8(index + 1) }
        #expect(Fetcher.pair(&cpu, at: 0xFFFF_FF00, memory: &bus) == 0x0807_0605_0403_0201)
        #expect(cpu.instruction(at: 0xFFFF_FF04, memory: &bus) == 0x0807_0605)
    }
}
