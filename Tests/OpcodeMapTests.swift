import Testing
@testable import i860Xp

/// Every value of the opcode field, against the table of Appendix B that defines
/// them: the REG-format opcodes on page B-4. It was read from the PDF by geometry —
/// the text layer interleaves the bit columns of a table and cannot be trusted for one.
///
/// Page B-4 defines fifty-nine of the sixty-four REG-format opcodes. The five it does
/// not are 0x06, and the four the table marks `11xx10`: a "high" logical instruction
/// with its src1 field saying "register", which is meaningless, since the high forms
/// take a sixteen-bit constant.
@Suite struct OpcodeMapTests {
    static let IT: UInt32 = 1 << 8

    /// The opcodes page B-4 leaves reserved.
    static let reserved: Set<UInt32> = [0x06, 0x32, 0x36, 0x3A, 0x3E]

    /// A word that exercises `opcode` without tripping anything else: zero registers,
    /// zero offsets, and for the two escapes a sub-opcode the manual defines.
    static func word(_ opcode: UInt32) -> UInt32 {
        switch opcode {
        case 0x12: return opcode << 26 | 0x30        // the F-P escape: fadd
        case 0x13: return opcode << 26 | 2           // the core escape: calli
        default: return opcode << 26
        }
    }

    /// Runs one instruction from a clean machine and says whether it took the
    /// instruction trap.
    static func traps(_ opcode: UInt32) -> Bool {
        var (cpu, bus) = machine([word(opcode), Asm.nop, Asm.nop, Asm.nop])
        step(&cpu, &bus, 1)
        return cpu[.psr] & IT != 0
    }

    /// Only the five reserved encodings — and `trap` itself, which is an instruction
    /// whose whole effect is the trap — set IT.
    @Test func exactlyTheReservedOpcodesTrap() {
        var unexpected: [String] = []
        for opcode in UInt32(0)...0x3F {
            let shouldTrap = Self.reserved.contains(opcode) || opcode == 0x11   // 0x11 is trap
            let did = Self.traps(opcode)
            if did != shouldTrap {
                unexpected.append("0x\(String(opcode, radix: 16)) \(did ? "trapped" : "did not trap")")
            }
        }
        #expect(unexpected.isEmpty, "against Table B-4: \(unexpected.joined(separator: ", "))")
    }
}
