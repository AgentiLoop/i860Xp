import Testing
@testable import i860Xp

/// Small byte excerpts examined directly in dimension_eeprom.bin, SHA-256
/// c4d8328b5a39ce3a807319305cf66349e5cb7617abdfc9d8559c6d9eb727faba.
/// These test the observed firmware encoding, not a physical board's wiring.
struct ROMFetchEvidenceTests {
    @Test func resetBranchReachesFirmwareEntry() {
        var cpu = i860Xp()
        cpu.reset()
        cpu.compilesTraces = false
        var bus = TestBus()
        // File 0x1FF00...0x1FF1F: eight little-endian shl r0,r0,r0 words.
        for offset in stride(from: 0, to: 32, by: 4) {
            bus.boot.replaceSubrange(offset..<(offset + 4), with: [0x00, 0x00, 0x00, 0xA0])
        }
        // File 0x1FF20: br -32705; 0x1FF24: its delay instruction.
        bus.boot.replaceSubrange(32..<40, with: [0x3F, 0x80, 0xFF, 0x6B, 0x00, 0x00, 0x00, 0xA0])
        // Intel 240330-002 §3.3.5 gives reset PC FFFFFF00; PRM §5.11
        // gives the delayed branch. FFFFFF24 + (-32705 * 4) = FFFE0020.
        step(&cpu, &bus, 10)
        #expect(cpu.pc == 0xFFFE_0020)
        #expect(cpu.executed == 10)
        #expect(!cpu.trapQueued)
    }

    @Test func firmwareReturnAddressMaterialization() {
        var cpu = i860Xp()
        cpu.reset()
        cpu.compilesTraces = false
        cpu.pc = 0xFFFE_0154
        var bus = TestBus()
        // Actual file bytes at 0x154...0x15B, not Asm-generated words:
        // orh 0xFFFE,r0,r16; or 0x0168,r16,r16 (PRM §5.10).
        bus.boot.replaceSubrange(0x54..<0x5C, with: [0xFE, 0xFF, 0x10, 0xEC, 0x68, 0x01, 0x10, 0xE6])
        // Isolate the two firmware instructions from the following store before caching.
        bus.boot.replaceSubrange(0x5C..<0x60, with: [0x00, 0x00, 0x00, 0xA0])
        #expect(Fetcher.fetchWord(&cpu, at: 0xFFFE_0154, memory: &bus) == 0xEC10_FFFE)
        #expect(Fetcher.fetchWord(&cpu, at: 0xFFFE_0158, memory: &bus) == 0xE610_0168)
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 16] == 0xFFFE_0000)
        cpu.cycle(memory: &bus)
        #expect(cpu[r: 16] == 0xFFFE_0168)
    }
}
