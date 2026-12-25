// Floating-point pipeline stage (64-bit payload, precision tag, optional restored
// fsr status) and the overflow/underflow/inexact record.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 6 (pipeline stages); section 7.9 (restored fsr status).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A, Chapter 6  a pipeline stage holds a result and its precision (fsr ARP/MRP/IRP/LRP).
//   §7.4.2    overflow, underflow and inexact are the three result-exception conditions.
//   §7.9.4    a stage can carry result status restored by st.c fsr with U set.

@usableFromInline struct PipeSlot: Sendable, Equatable {
    @usableFromInline var reloadedFlags: UInt32? = nil, double = false, value: UInt64 = 0
    /// §7.4.1: a dual result produced with FTE clear can retain its exception history in T.
    @usableFromInline var maskedRangeResult = false

    @inlinable init() { }

    /// The low 32 bits of the payload, ignoring the precision tag.
    @inlinable var single: UInt32 { UInt32(truncatingIfNeeded: value) }

    /// A narrow result lands in the low lane; whatever sat in the high lane stays there.
    @inlinable mutating func set(single bits: UInt32) {
        self = Self.fresh(payload: (value & 0xFFFF_FFFF_0000_0000) | UInt64(bits), wide: false)
    }

    @inlinable mutating func set(double bits: UInt64) {
        self = Self.fresh(payload: bits, wide: true)
    }

    /// Takes over another stage's result at its own precision, plus its restored status.
    @inlinable mutating func load(_ result: PipeSlot) {
        if result.double { set(double: result.value) } else { set(single: result.single) }
        reloadedFlags = result.reloadedFlags
        maskedRangeResult = result.maskedRangeResult
    }

    @inlinable static func fresh(payload: UInt64, wide: Bool) -> PipeSlot {
        var slot = PipeSlot()
        slot.value = payload
        slot.double = wide
        return slot
    }
}

/// Overflow, underflow and inexact packed as three bits of one byte.
@usableFromInline struct ResultFlags: Sendable, Equatable {
    @usableFromInline var packed: UInt8 = 0

    @inlinable init() { }

    @inlinable func has(_ bit: UInt8) -> Bool { packed & bit != 0 }
    @inlinable mutating func put(_ bit: UInt8, _ on: Bool) { packed = on ? packed | bit : packed & ~bit }

    @inlinable var overflow: Bool { get { has(1) } set { put(1, newValue) } }
    @inlinable var underflow: Bool { get { has(2) } set { put(2, newValue) } }
    @inlinable var inexact: Bool { get { has(4) } set { put(4, newValue) } }
    @inlinable var nothingRaised: Bool { packed == 0 }
}
