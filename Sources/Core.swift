// Upstream credit: Jason Eckhardt wrote the original i860 emulator used by Previous;
// Simon Schubiger made its Previous/NeXTdimension changes. These credits are stated in
// Previous r1901, src/dimension/i860.cpp:7-14, and preserved with the original license
// notice in this package's NOTICE and LICENSE. They are not a claim that every routine
// in this Swift implementation was copied from that file; per-routine origin remains
// limited to the evidence in Documentation/. The Intel references below remain applicable.
// Upstream: https://svn.code.sf.net/p/previous/code/!svn/bc/1901/trunk/src/dimension/i860.cpp
//
// Processor value: the i860Xp state model, its public interface (register subscripts,
// reset, run, cycle, debugger fetch, state comparison) and the short names the per-unit files
// use to reach each other.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 3 (register model, psr, epsr, fsr); section 2.4 (double-register pairs); Appendix C
//   (one cycle per instruction or aligned pair).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 3  the register set: r0-r31, f0-f31, fir, psr, dirbase, db, fsr, epsr, KR, KI, T, MERGE.
//   §2.4      a double occupies an even/odd pair, bits 31..0 in the even register.
//   page 3-5  BE in epsr (bigEndian).
//   §7.8, Table 7-2  RESET (see ProcessorReset.swift).
//   §6.8      dual-instruction mode state (ExecutionState.swift).
// The Swift interface and the counters are this package's own. See Documentation/Processor-core.md.

// MARK: - The processor

public struct i860Xp: Sendable {
    /// Numbers 0...5 exist on both models; bear, ccr and p0...p3 (6...11) only on the N11.
    public enum ControlRegister: Int, Sendable { case fir = 0, psr, dirbase, db, fsr, epsr, bear, ccr, p0, p1, p2, p3 }

    /// XP is the only execution model. The model argument remains source-compatible.
    public var model: i860XpModel { .n11 }

    @usableFromInline typealias Bank32 = Bank<X4<X8<UInt32>>, UInt32>
    @usableFromInline typealias Operation = RoundingKit.Operation
    @usableFromInline enum LockState: Sendable { case none, locked, unlocked }

    // Host-visible counters and run state.
    public var pc: UInt32 = Consts.vectorAddress
    public var stopped = true
    public var executed: UInt64 = 0
    public var faultAddress: UInt32 = 0

    // Register files: integer, floating, control (the N11's bear, ccr, p0...p3 included), and the 64-bit specials.
    @usableFromInline var r = Bank32(X4(repeating: X8(repeating: 0)))
    @usableFromInline var f = Bank32(X4(repeating: X8(repeating: 0)))
    @usableFromInline var c = ControlFile()
    @usableFromInline var kr: UInt64 = 0, ki: UInt64 = 0, merge: UInt64 = 0
    @usableFromInline var t: UInt64 = 0 {
        didSet { tMaskedPrecision = nil }
    }
    /// Source precision at which a masked dual range result in T remains exempt (§7.4.1).
    @usableFromInline var tMaskedPrecision: Bool? = nil

    // Pipelines, each owning its stages and how they move.
    @usableFromInline var adder = AdderPipe()
    @usableFromInline var multiplier = MultiplierPipe()
    @usableFromInline var loader = LoadPipe()
    @usableFromInline var graphics = PipeSlot()

    // Sequencing (ExecutionState.swift).
    @usableFromInline var mode = ModeSchedule()
    @usableFromInline var notes = PairNotes()
    @usableFromInline var completion = Completion.sequential
    /// fir holds a trap's address that no ld.c has read.
    @usableFromInline var firUnread = false

    // Owed result-exception record.
    @usableFromInline var adderFlags = ResultFlags(), multFlags = ResultFlags()
    @usableFromInline var owedReg = 0
    @usableFromInline var owedWide = false

    // Lock sequence, and `executed` when it began (the watchdog's zero).
    @usableFromInline var lockState = LockState.none
    @usableFromInline var lockedAt: UInt64 = 0

    /// N11: the instruction that raised the pending trap autoincrements (epsr AI at trap entry).
    @usableFromInline var aiTrapped = false

    // Caches: XP instruction pairs, TLB, and recent-page shortcuts.
    @usableFromInline var pageCache = PageCache()
    @usableFromInline var readPageMemo = PageMemo(), writePageMemo = PageMemo(), fetchPageMemo = PageMemo()
    /// The XP's 16 KB instruction cache; nil while empty.
    @usableFromInline var wideCache: WideFetchCache? = nil
    /// The N11's 16 KB data cache; nil until a line is filled (DataCache.swift).
    @usableFromInline var dataCache: DataCache? = nil
    /// N11: the page attributes (WT, CD) and lock state of the data access in progress.
    @usableFromInline var dataAccess: UInt32 = 0
    /// N11: bear has been read since RESET or the last bus/parity error trap (§2.2.10).
    @usableFromInline var bearRead = false
    /// N11 DCCU: NEWCURR, and STAT's InLoop (bit 0) and Nested (bit 1) (DetachedCCU.swift).
    @usableFromInline var ccuCount: UInt32 = 0
    @usableFromInline var ccuState: UInt8 = 0

    /// The address of the trace table while `compilesTraces` is on, else 0 (TraceCompiler.swift).
    /// On by default where native traces exist (Apple silicon).
    @usableFromInline var traceTable: UInt = i860Xp.defaultTraceTable

    #if arch(arm64) && canImport(Darwin)
    @usableFromInline static var defaultTraceTable: UInt { TraceTable.shared.handle }
    #else
    @usableFromInline static var defaultTraceTable: UInt { 0 }
    #endif

    public init() {}

    /// An XP processor, halted until `reset`; the legacy model argument is ignored.
    public init(model: i860XpModel) {}

    // MARK: - Public interface

    @inlinable public subscript(r index: Int) -> UInt32 {
        get { r.peek(index) }
        set { setR(index & 31, newValue) }
    }

    @inlinable public subscript(f index: Int) -> UInt32 {
        get { f.peek(index) }
        set { setFS(index & 31, newValue) }
    }

    /// Raw control-register access for the host: no masking, no protection.
    @inlinable public subscript(control: ControlRegister) -> UInt32 {
        @inline(__always) get { c[control.rawValue] }
        @inline(__always) set { c[control.rawValue] = newValue }
    }

    @inlinable @inline(__always) public var bigEndian: Bool { c[5] & Consts.epsrBE != 0 }

    /// RESET the XP. The legacy model argument is ignored.
    public mutating func reset(interruptPin: Bool = true, model: i860XpModel? = nil) {
        Resetter.reset(&self, interruptPin: interruptPin, model: .n11)
    }

    public func hasSameState(as other: borrowing i860Xp) -> Bool { Resetter.hasSameState(self, as: other) }

    @inlinable @discardableResult
    public mutating func run<Bus: i860XpBus>(memory: inout Bus, instructions count: Int) -> Int {
        Stepper.run(&self, memory: &memory, instructions: count)
    }

    @inlinable public mutating func cycle<Bus: i860XpBus>(memory: inout Bus) { Stepper.cycle(&self, memory: &memory) }

    public mutating func instruction<Bus: i860XpBus>(at address: UInt32, memory: inout Bus) -> UInt32? {
        Fetcher.instruction(&self, at: address, memory: &memory)
    }

    // MARK: - Derived views of the state

    @inlinable @inline(__always) var interlocked: Bool { lockState != .none }
    @inlinable @inline(__always) var trapQueued: Bool { completion.isTrap }
    @inlinable @inline(__always) var owedRange: Range<Int> {
        mutating get { owedReg ..< owedReg + (owedWide ? 2 : 1) }
    }

    // MARK: - Short names for the unit files
    // Each group below lends the processor the entry points of one unit file.

    // ProcessorReset
    @inlinable mutating func flushFetchCache() { Resetter.flushFetchCache(&self) }
    @inlinable mutating func emptyPageCache() { Resetter.emptyPageCache(&self) }

    // Traps
    @inlinable mutating func enterTrap(_ trapReturnPC: UInt32) { TrapUnit.enterTrap(&self, trapReturnPC) }
    @inlinable mutating func unrecognized() { TrapUnit.unrecognized(&self) }

    // InstructionFetch, InstructionFields, InstructionDecoder
    @inlinable @inline(__always) static func src1(_ opword: UInt32) -> Int { InstructionWord(opword).source1 }
    @inlinable @inline(__always) static func src2(_ opword: UInt32) -> Int { InstructionWord(opword).source2 }
    @inlinable @inline(__always) static func dest(_ opword: UInt32) -> Int { InstructionWord(opword).destination }
    @inlinable @inline(__always) static func immediate(_ opword: UInt32) -> UInt32 { InstructionWord(opword).immediate }
    @inlinable @inline(__always) static func joinedImmediate(_ opword: UInt32) -> UInt32 { InstructionWord(opword).splitImmediate }

    // MemoryAccess
    @inlinable @inline(__always) mutating func dataAddress<Bus: i860XpBus>(_ address: UInt32, write: Bool, size: UInt32, memory: inout Bus) -> UInt32? { DataPort.dataAddress(&self, address, write: write, size: size, memory: &memory) }
    @inlinable @inline(__always) mutating func read8<Bus: i860XpBus>(_ address: UInt32, memory: inout Bus) -> UInt8 { DataPort.read8(&self, address, memory: &memory) }
    @inlinable @inline(__always) mutating func read16<Bus: i860XpBus>(_ address: UInt32, memory: inout Bus) -> UInt16 { DataPort.read16(&self, address, memory: &memory) }
    @inlinable @inline(__always) mutating func read32<Bus: i860XpBus>(_ address: UInt32, memory: inout Bus) -> UInt32 { DataPort.read32(&self, address, memory: &memory) }
    @inlinable @inline(__always) mutating func laneAddress(_ address: UInt32, _ index: UInt32) -> UInt32 { DataPort.laneAddress(&self, address, index) }

    // IntegerInstructions
    @inlinable @inline(__always) mutating func rightOperand(_ opword: UInt32) -> UInt32 { IntegerOps.rightOperand(&self, opword) }

    // MemoryInstructions, ControlInstructions
    @inlinable @inline(__always) static func fpWidth(_ opword: UInt32) -> UInt32 { LoadStoreOps.fpWidth(opword) }
    @inlinable mutating func pixelStore<Bus: i860XpBus>(_ opword: UInt32, memory: inout Bus) { LoadStoreOps.pixelStore(&self, opword, memory: &memory) }
    @inlinable mutating func storeControl(_ opword: UInt32) { ControlRegisterOps.storeControl(&self, opword) }

    // FloatingPointDecoder, FloatingPointPipelines
    @inlinable @inline(__always) static func sourceIsDouble(_ opword: UInt32) -> Bool { FPDispatch.sourceIsDouble(opword) }
    @inlinable @inline(__always) static func resultIsDouble(_ opword: UInt32) -> Bool { FPDispatch.resultIsDouble(opword) }
    @inlinable @inline(__always) static func isPipelined(_ opword: UInt32) -> Bool { FPDispatch.isPipelined(opword) }
    @inlinable @inline(__always) static func makeLatch(_ double: Bool, _ wide: Double, _ single: Float) -> PipeSlot { FPDispatch.makeLatch(double, wide, single) }
    @inlinable mutating func floatingPoint(_ opword: UInt32) { FPDispatch.floatingPoint(&self, opword) }
    @inlinable @inline(__always) mutating func setF(_ index: Int, from slot: PipeSlot) { FPPipes.setF(&self, index, from: slot) }
    @inlinable @inline(__always) mutating func pixelResult(_ opword: UInt32, _ result: UInt64) { FPPipes.pixelResult(&self, opword, result) }

    // FloatingPointExceptions
    @inlinable @inline(__always) static func isBadInput(_ bits: UInt64, double: Bool) -> Bool { FPStatus.isBadInput(bits, double: double) }
    @inlinable mutating func flagSourceFault(_ invalid: Bool) -> Bool { FPStatus.flagSourceFault(&self, invalid) }
    @inlinable static func status<T: BinaryFloatingPoint>(of result: T, wanted: Double, exact: Bool) -> ResultFlags { FPStatus.status(of: result, wanted: wanted, exact: exact) }
    @inlinable @inline(__always) mutating func noteAdder(_ status: ResultFlags, into register: Int, wide: Bool = false) { FPStatus.noteAdder(&self, status, into: register, wide: wide) }
    @inlinable @inline(__always) mutating func isReportable(_ status: ResultFlags) -> Bool { FPStatus.isReportable(&self, status) }
    @inlinable mutating func resultExceptionTaken(overlapping destination: Range<Int>) -> Bool { FPStatus.resultExceptionTaken(&self, overlapping: destination) }
    @inlinable mutating func resultExceptionTaken() -> Bool { FPStatus.resultExceptionTaken(&self) }

    // FloatingPointMultiplier, FloatingPointAdder
    @inlinable mutating func multiply(_ opword: UInt32) { MultiplierUnit.multiply(&self, opword) }
    @inlinable mutating func addOrSubtract(_ opword: UInt32, subtracting: Bool) { AdderUnit.addOrSubtract(&self, opword, subtracting: subtracting) }

    // GraphicsInstructions, DualOperations
    @inlinable mutating func dualOperation(_ opword: UInt32) { DualOps.dualOperation(&self, opword) }
}
