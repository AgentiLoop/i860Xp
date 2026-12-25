@testable import i860Xp

/// 1 MiB of memory repeating through the address space, most significant byte first,
/// with a separate boot ROM and an interrupt line.
struct TestBus: i860XpBus {
    var ram = [UInt8](repeating: 0, count: 1 << 20)
    var boot = [UInt8](repeating: 0, count: 256)
    var interruptRequest = false
    var needsAttention = false
    var writes = 0

    mutating func readByte(at address: UInt32) -> UInt8 { ram[Int(address) & 0xFFFFF] }
    mutating func readWord(at address: UInt32) -> UInt16 {
        UInt16(readByte(at: address)) << 8 | UInt16(readByte(at: address &+ 1))
    }
    mutating func longRead(at address: UInt32) -> UInt32 {
        UInt32(readWord(at: address)) << 16 | UInt32(readWord(at: address &+ 2))
    }
    mutating func writeByte(_ value: UInt8, at address: UInt32) {
        ram[Int(address) & 0xFFFFF] = value
        writes += 1
    }
    mutating func writeWord(_ value: UInt16, at address: UInt32) {
        writeByte(UInt8(value >> 8), at: address)
        writeByte(UInt8(truncatingIfNeeded: value), at: address &+ 1)
    }
    mutating func writeLong(_ value: UInt32, at address: UInt32) {
        writeWord(UInt16(value >> 16), at: address)
        writeWord(UInt16(truncatingIfNeeded: value), at: address &+ 2)
    }
    mutating func readBootByte(at address: UInt32) -> UInt8 { boot[Int(address) & 0xFF] }

    /// Instructions as the processor fetches them outside CS8 mode: little-endian
    /// words, so each lies in the other half of its 64 bits on this bus.
    mutating func load(_ program: [UInt32], at address: UInt32) {
        for (index, word) in program.enumerated() { writeLong(word, at: (address &+ UInt32(index) * 4) ^ 4) }
    }

    /// A page-table entry or other little-endian long.
    mutating func writeLittleLong(_ value: UInt32, at address: UInt32) { writeLong(value, at: address ^ 4) }
    mutating func readLittleLong(at address: UInt32) -> UInt32 { longRead(at: address ^ 4) }
}

/// A processor out of reset and out of CS8 mode, with `program` at $1000.
func machine(_ program: [UInt32], bigEndian: Bool = false) -> (i860Xp, TestBus) {
    var cpu = i860Xp()
    cpu.compilesTraces = false      // the interpreter is the reference; trace tests turn traces on
    cpu.reset()
    cpu[.dirbase] = 0
    if bigEndian { cpu[.epsr] |= 0x0080_0000 }
    cpu.pc = 0x1000
    for index in 1..<32 { cpu[r: index] = 0 }
    var bus = TestBus()
    bus.load(program, at: 0x1000)
    return (cpu, bus)
}

/// Runs until `count` instructions have been executed.
func step(_ cpu: inout i860Xp, _ bus: inout TestBus, _ count: Int) {
    let end = cpu.executed + UInt64(count)
    while cpu.executed < end { cpu.cycle(memory: &bus) }
}

// Encodings, from the instruction formats of the Programmer's Reference Manual.
enum Asm {
    static let nop: UInt32 = 0xA000_0000
    static let fnop: UInt32 = 0xB000_0000

    static func rrr(_ opcode: UInt32, _ src1: Int, _ src2: Int, _ dest: Int) -> UInt32 {
        opcode << 26 | UInt32(src2) << 21 | UInt32(dest) << 16 | UInt32(src1) << 11
    }
    static func imm(_ opcode: UInt32, _ value: Int, _ src2: Int, _ dest: Int) -> UInt32 {
        opcode << 26 | UInt32(src2) << 21 | UInt32(dest) << 16 | UInt32(UInt16(truncatingIfNeeded: value))
    }
    static func addui(_ value: Int, _ b: Int, _ d: Int) -> UInt32 { imm(0x21, value, b, d) }
    static func subu(_ a: Int, _ b: Int, _ d: Int) -> UInt32 { rrr(0x22, a, b, d) }
    static func adds(_ a: Int, _ b: Int, _ d: Int) -> UInt32 { rrr(0x24, a, b, d) }
    static func addsi(_ value: Int, _ b: Int, _ d: Int) -> UInt32 { imm(0x25, value, b, d) }
    static func subsi(_ value: Int, _ b: Int, _ d: Int) -> UInt32 { imm(0x27, value, b, d) }
    static func ori(_ value: Int, _ b: Int, _ d: Int) -> UInt32 { imm(0x39, value, b, d) }
    static func orh(_ value: Int, _ b: Int, _ d: Int) -> UInt32 { imm(0x3B, value, b, d) }
    /// The two instructions that load a 32-bit constant.
    static func li(_ value: UInt32, _ d: Int) -> [UInt32] {
        [orh(Int(value >> 16), 0, d), ori(Int(value & 0xFFFF), d, d)]
    }
    /// Stores and short branches split their 16-bit constant around the src1 field.
    static func split(_ opcode: UInt32, _ value: Int, _ src1: Int, _ src2: Int, low: UInt32 = 0) -> UInt32 {
        let bits = UInt32(UInt16(truncatingIfNeeded: value))
        return opcode << 26 | UInt32(src2) << 21 | (bits >> 11) << 16 | UInt32(src1) << 11 | bits & 0x7FF | low
    }
    static func stb(_ src: Int, _ offset: Int, _ base: Int) -> UInt32 { split(0x03, offset, src, base) }
    static func sts(_ src: Int, _ offset: Int, _ base: Int) -> UInt32 { split(0x07, offset & ~1, src, base) }
    static func stl(_ src: Int, _ offset: Int, _ base: Int) -> UInt32 { split(0x07, offset & ~3, src, base, low: 1) }
    static func ldb(_ offset: Int, _ base: Int, _ d: Int) -> UInt32 { imm(0x01, offset, base, d) }
    static func lds(_ offset: Int, _ base: Int, _ d: Int) -> UInt32 { imm(0x05, offset & ~1, base, d) }
    static func ldl(_ offset: Int, _ base: Int, _ d: Int) -> UInt32 { imm(0x05, offset & ~3 | 1, base, d) }
    static func ldc(_ register: i860Xp.ControlRegister, _ d: Int) -> UInt32 { rrr(0x0C, 0, register.rawValue, d) }
    static func stc(_ src: Int, _ register: i860Xp.ControlRegister) -> UInt32 { rrr(0x0E, src, register.rawValue, 0) }
    static func long(_ opcode: UInt32, _ offset: Int) -> UInt32 { opcode << 26 | UInt32(bitPattern: Int32(offset)) & 0x03FF_FFFF }
    /// The six long branches take consecutive opcodes, counted up from br's.
    private enum Far: UInt32 { case br = 0x1A, call, bc, bct, bnc, bnct }
    static func br(_ offset: Int) -> UInt32 { long(Far.br.rawValue, offset) }
    static func call(_ offset: Int) -> UInt32 { long(Far.call.rawValue, offset) }
    static func bc(_ offset: Int) -> UInt32 { long(Far.bc.rawValue, offset) }
    static func bct(_ offset: Int) -> UInt32 { long(Far.bct.rawValue, offset) }
    static func bnc(_ offset: Int) -> UInt32 { long(Far.bnc.rawValue, offset) }
    static func bnct(_ offset: Int) -> UInt32 { long(Far.bnct.rawValue, offset) }
    static func bri(_ src: Int) -> UInt32 { rrr(0x10, src, 0, 0) }
    static func calli(_ src: Int) -> UInt32 { rrr(0x13, src, 0, 0) | 2 }
    static func bte(_ a: Int, _ b: Int, _ offset: Int) -> UInt32 { split(0x16, offset, a, b) }
    static func btne(_ a: Int, _ b: Int, _ offset: Int) -> UInt32 { split(0x14, offset, a, b) }
    static func bla(_ a: Int, _ b: Int, _ offset: Int) -> UInt32 { split(0x2D, offset, a, b) }
    static let trap: UInt32 = 0x11 << 26
    static let intovr: UInt32 = 0x13 << 26 | 4

    /// A floating-point instruction: `flags` are P $400, D $200, S $100, R $080.
    static func fp(_ operation: UInt32, _ src1: Int, _ src2: Int, _ dest: Int, _ flags: UInt32) -> UInt32 {
        rrr(0x12, src1, src2, dest) | flags | operation
    }
    static let ss: UInt32 = 0, sd: UInt32 = 0x080, dd: UInt32 = 0x180, piped: UInt32 = 0x400, dual: UInt32 = 0x200
    static func ixfr(_ src: Int, _ fdest: Int) -> UInt32 { rrr(0x02, src, 0, fdest) }
    static func fxfr(_ fsrc: Int, _ dest: Int) -> UInt32 { fp(0x40, fsrc, 0, dest, 0) }
    /// fld and fst with a constant displacement: `size` 4, 8 or 16.
    static func fld(_ offset: Int, _ base: Int, _ fdest: Int, size: Int, increment: Bool = false, piped: Bool = false) -> UInt32 {
        let low = (size == 8 ? 0 : size == 16 ? 4 : 2) | (increment ? 1 : 0)
        return imm(piped ? 0x19 : 0x09, offset & ~(size - 1) | low, base, fdest)
    }
    static func fst(_ fsrc: Int, _ offset: Int, _ base: Int, size: Int, increment: Bool = false) -> UInt32 {
        let low = (size == 8 ? 0 : size == 16 ? 4 : 2) | (increment ? 1 : 0)
        return imm(0x0B, offset & ~(size - 1) | low, base, fsrc)
    }
    static func pstd(_ fsrc: Int, _ offset: Int, _ base: Int) -> UInt32 { imm(0x0F, offset & ~7, base, fsrc) }
}
