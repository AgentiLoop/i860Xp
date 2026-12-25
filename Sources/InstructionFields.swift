// Instruction-word field extraction: the three register fields, the 16-bit and split
// immediates and the 26-bit branch displacement.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix B (instruction formats; immediate offsets, pages B-2 and B-3).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix B  the REG and CTRL formats: src2, dest and src1 register fields, the 16-bit
//             immediate, the split 16-bit constant of stores and bte/btne/bla, and the 26-bit
//             word displacement of br, call, bc and bnc, counted from the next instruction.

/// One fetched instruction word, read through named fields. A value, not a namespace: decoders
/// hold the word they are taking apart and ask it for its parts.
@usableFromInline struct InstructionWord: Sendable, Equatable {
    @usableFromInline let bits: UInt32

    @inlinable @inline(__always) init(_ bits: UInt32) { self.bits = bits }

    /// The five-bit register number whose lowest bit sits at `low`.
    @inlinable @inline(__always) func register(at low: UInt32) -> Int {
        Int(truncatingIfNeeded: (bits >> low) & 0b11111)
    }

    @inlinable var source1: Int { @inline(__always) get { register(at: 11) } }
    @inlinable var destination: Int { @inline(__always) get { register(at: 16) } }
    @inlinable var source2: Int { @inline(__always) get { register(at: 21) } }

    /// Treats the low `width` bits of `raw` as two's complement and widens to 32 bits.
    @inlinable @inline(__always) static func widen(_ raw: UInt32, width: UInt32) -> UInt32 {
        let unused = 32 - width
        return UInt32(bitPattern: Int32(bitPattern: raw << unused) >> unused)
    }

    /// The low 16 bits, sign-extended.
    @inlinable var immediate: UInt32 { @inline(__always) get { Self.widen(bits & 0xFFFF, width: 16) } }

    /// The store/branch constant: its top five bits borrow the dest field, the rest is bits 10..0.
    @inlinable var splitImmediate: UInt32 {
        @inline(__always) get { Self.widen(UInt32(destination) << 11 | bits & 0x7FF, width: 16) }
    }

    /// The 26-bit word displacement of br/call/bc/bnc, sign-extended.
    @inlinable var longOffset: UInt32 { @inline(__always) get { Self.widen(bits & 0x03FF_FFFF, width: 26) } }

    /// Branch destinations count words from the instruction after the one at `pc`.
    @inlinable @inline(__always) func longTarget(at pc: UInt32) -> UInt32 { pc &+ 4 &+ longOffset &<< 2 }
    @inlinable @inline(__always) func shortTarget(at pc: UInt32) -> UInt32 { pc &+ 4 &+ splitImmediate &<< 2 }
}
