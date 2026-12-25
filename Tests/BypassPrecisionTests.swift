import Testing
@testable import i860Xp

struct BypassPrecisionTests {
    @Test func matchingPrecisionPreservesBits() {
        let toSingle = i860Xp.makeLatch(false, 0, -3.5)
        let wide = i860Xp.makeLatch(true, -7.25, 0)
        #expect(toSingle.single == Float(-3.5).bitPattern)
        #expect(wide.value == Double(-7.25).bitPattern)
    }

    @Test func unsupportedMismatchUsesRawLanes() {
        var slot = PipeSlot()
        slot.set(double: 0x4000_0000_4040_0000)
        #expect(slot.single == Float(3).bitPattern)
        slot.set(single: Float(5).bitPattern)
        #expect(slot.value == 0x4000_0000_40A0_0000)
    }

    @Test func mismatchedAdderBypassDoesNotSynthesizeZero() {
        var cpu = i860Xp()
        cpu.reset(interruptPin: false)
        cpu.adder.exit.set(double: 0x4000_0000_4040_0000)
        cpu[f: 3] = Float(2).bitPattern
        cpu.addOrSubtract(Asm.fp(0x30, 4, 3, 4, Asm.ss | Asm.piped), subtracting: false)
        #expect(cpu.adder.entry.single == Float(5).bitPattern)
    }
}
