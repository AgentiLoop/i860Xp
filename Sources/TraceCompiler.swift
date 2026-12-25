// Native AArch64 traces for the XP quiet lane. Integer operations and closing branches
// compile natively; memory and floating-point words use Dispatcher.runQuiet callbacks.
// Floating-point pipelines, rounding, status and XP pipeline-use traps remain interpreter-owned.
// Memory cycles poll interrupts and bus faults; FP-only cycles do not. Every exit counts
// only the executed words and replays only the instruction-cache lookups reached.
// References: Intel i860 manuals, integer instructions and control transfers;
// Arm Architecture Reference Manual for A-profile, C6 (A64 base instruction encodings).

#if canImport(Darwin)
import Darwin
#endif

#if arch(arm64) && canImport(Darwin)
/// libSystem
@_silgen_name("sys_icache_invalidate")
private func invalidateInstructionCache(_ start: UnsafeMutableRawPointer, _ length: Int)
#endif

/// Faults the tests plant in generated code to prove the differential tests notice them.
@usableFromInline enum TraceMutation: CaseIterable, Sendable {
    case adduCarryIgnored          // addu leaves CC clear
    case subsUnsignedCondition     // subs sets CC from the unsigned compare
    case overflowDropped           // adds/subs never write OF
    case shiftCountForgotten       // shr does not record SC
    case logicConditionInverted    // logical ops set CC on a non-zero result
    case fpCallbackSkipped        // FP word is counted without executing it
    case fpCallbackStateLost      // discard the callback's pipeline and status changes
    case fpCallbackUsesNearest    // callback ignores the current directed rounding mode
    case loopConditionNew          // bla branches on the LCC it computes, not the one before it
    case branchSenseInverted       // bc.t and bnc.t swapped
    case skippedSlotCounted        // a bc.t/bnc.t not taken still counts its delay slot
    case busCycleNotPolled         // a cycle with a load or store skips the INT-pin poll
    case memoryTrapCountedPast     // a trapping load or store lets the trace run on
    case fpCallbackPolls           // a cycle of FP words run by callback polls the INT pin
    case busFaultNotTaken          // the N11's poll skips its bus/parity fault check
}

/// How a trace run went, for the run loop: `.branched` and `.chores` owe the end-of-cycle chores.
@usableFromInline enum TraceRun: Sendable { case declined, ran, branched, chores }

/// One compiled trace and what must hold for it to run.
@usableFromInline final class CompiledTrace: @unchecked Sendable {
    /// (processor, aux, resume) -> 0 when finished, else the service it returns for; aux holds
    /// psr, epsr and branch state. The code addresses the processor's integer file.
    /// Entering with a service's number resumes after it.
    @usableFromInline typealias Entry = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> UInt32
    /// Service n + 1: its kind (0 run the word, 1 run it and poll, as it used the bus) and word index.
    let services: [(kind: UInt32, index: Int)]
    /// What the hot path reads, as buffers allocated once and never freed (a trace lives for the
    /// process, as its code does), so reading them costs no reference counting.
    @usableFromInline struct Service {
        @usableFromInline let kind: UInt32, index: Int32, address: UInt32, opword: UInt32
        @usableFromInline init(kind: UInt32, index: Int32, address: UInt32, opword: UInt32) {
            (self.kind, self.index, self.address, self.opword) = (kind, index, address, opword)
        }
    }
    struct Line { let tag: UInt32, pair: UInt64 }
    @usableFromInline let serviceTable: UnsafeMutableBufferPointer<Service>
    let lineTable: UnsafeMutableBufferPointer<Line>
    /// The planted fault the table compiled it with (tests only).
    @usableFromInline let mutation: TraceMutation?
    /// The table that made it (its handle) and its registry number, set once by that table.
    var table: UInt = 0, number: UInt16 = 0

    @usableFromInline let entry: Entry
    let lines: [(tag: UInt32, pair: UInt64)]
    let words: Int
    /// The delay slot's address when the trace ends with a delayed branch and its slot.
    let slot: UInt32?
    let addresses: [UInt32]

    init(entry: Entry, lines: [(tag: UInt32, pair: UInt64)], words: Int, slot: UInt32?,
         addresses: [UInt32], opwords: [UInt32],
         services: [(kind: UInt32, index: Int)] = [], mutation: TraceMutation? = nil) {
        self.services = services
        self.mutation = mutation
        serviceTable = .allocate(capacity: max(1, services.count))
        for (k, service) in services.enumerated() {
            serviceTable.initializeElement(at: k, to: Service(kind: service.kind, index: Int32(service.index),
                                                              address: addresses[service.index], opword: opwords[service.index]))
        }
        lineTable = .allocate(capacity: lines.count)
        for (k, line) in lines.enumerated() { lineTable.initializeElement(at: k, to: Line(tag: line.tag, pair: line.pair)) }
        self.slot = slot
        self.addresses = addresses
        self.entry = entry
        self.lines = lines
        self.words = words
    }
}

/// Every compiled trace by number (1-based), so a cache line can name its trace in 15 bits.
/// Traces live for the process; numbers are never reused. When it is full, new traces get no
/// number and are found through their table instead.
enum TraceRegistry {
    static let capacity = 0x7FFF
    nonisolated(unsafe) static let slots = UnsafeMutablePointer<Unmanaged<CompiledTrace>?>.allocate(capacity: capacity + 1)
    nonisolated(unsafe) private static var count = 0
    nonisolated(unsafe) private static let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        return lock
    }()

    /// A number for `trace` (kept alive for the process), or 0 when the registry is full.
    static func register(_ trace: CompiledTrace) -> UInt16 {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard count < capacity else { return 0 }
        count += 1
        slots[count] = .passRetained(trace)
        return UInt16(count)
    }
}

/// Compiled traces keyed by entry address. Traces depend only on the words they were made
/// from, so every processor may share one table. A processor holds its table by address (so
/// `i860Xp` stays a plain value), which is why tables live for the whole process.
@usableFromInline final class TraceTable: @unchecked Sendable {
    /// The table `compilesTraces` turns on.
    static let shared = TraceTable(payingOnly: true)

    /// What a trace must hold to run faster than the interpreter, in native words: entering it
    /// costs about what five native words save, and each service (a word or poll done by the
    /// interpreter) about one more (fitted on an M4 with traceBenchmark and traceBreakEven:
    /// 2 services and 6 native words ran at 1.03x, a 4-word trace without services at 0.9x,
    /// 5 services and 4 native words at 0.7x).
    static let entryCost = 5, serviceCost = 1

    /// A table of its own (the tests use one per run, some with a planted fault); never freed.
    /// `payingOnly` false compiles every trace it can (the tests' default, so every path is
    /// exercised); true is what `compilesTraces` uses.
    static func make(mutation: TraceMutation? = nil, capacity: Int = TraceTable.capacity,
                     payingOnly: Bool = false) -> TraceTable {
        let table = TraceTable(mutation: mutation, capacity: capacity, payingOnly: payingOnly)
        _ = Unmanaged.passRetained(table)
        return table
    }

    var handle: UInt { UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()) }

    static func at(_ handle: UInt) -> TraceTable {
        Unmanaged<TraceTable>.fromOpaque(UnsafeRawPointer(bitPattern: handle)!).takeUnretainedValue()
    }

    static let longest = 32         // lines per trace
    static let shortest = 2         // words per trace
    static let perAddress = 4
    /// Entry addresses (traces and refusals together) kept before the table forgets them all.
    static let capacity = 16_384

    let mutation: TraceMutation?
    let capacity: Int
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var traces: [UInt32: [CompiledTrace]] = [:]
    private var refused: Set<Refusal> = []

    /// An entry address and the pair cached there when nothing could be compiled.
    private struct Refusal: Hashable { let origin: UInt32, pair: UInt64 }
    /// Traces run so far, for the tests.
    /// Runs counted without the lock (tests only): exact for a table used from one thread.
    private let counter: UnsafeMutablePointer<Int> = {
        let counter = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        counter.initialize(to: 0)
        return counter
    }()

    /// The fast path's count of a run.
    func counted() { counter.pointee &+= 1 }

    /// Times the table has forgotten everything, for the tests.
    private(set) var forgotten = 0

    let payingOnly: Bool

    private init(mutation: TraceMutation? = nil, capacity: Int = TraceTable.capacity, payingOnly: Bool = false) {
        self.payingOnly = payingOnly
        self.mutation = mutation
        self.capacity = capacity
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    var runs: Int {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return counter.pointee
    }

    /// Entry addresses with traces, and refusals, currently remembered.
    var size: (traces: Int, refused: Int, forgotten: Int) {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return (traces.count, refused.count, forgotten)
    }

    /// Code that keeps changing (or a large program) would grow the table without end: past
    /// `capacity` it forgets every trace and refusal and starts again. The native code stays in
    /// the arena (another thread may be running it); only the table's memory is bounded.
    private func makeRoom() {
        guard traces.count + refused.count >= capacity else { return }
        traces.removeAll(keepingCapacity: true)
        refused.removeAll(keepingCapacity: true)
        for k in 0..<Self.recentSlots { recent[k] = Recent() }
        forgotten += 1
    }

    /// The last outcome at each entry address hash: the trace found or made there, or a
    /// refusal, for the first pair cached there. Checked before the dictionary, so a loop's
    /// lookup is one compare and a declined address costs no hashing.
    private struct Recent {
        var origin: UInt32 = .max, pair: UInt64 = 0
        var trace: Unmanaged<CompiledTrace>?
    }
    private static let recentSlots = 4096
    /// A fixed table behind a `let` pointer: an array in a class property costs a dynamic
    /// exclusivity check on every lookup, and every refilled line asks here.
    private let recent: UnsafeMutablePointer<Recent> = {
        let table = UnsafeMutablePointer<Recent>.allocate(capacity: TraceTable.recentSlots)
        table.initialize(repeating: Recent(), count: TraceTable.recentSlots)
        return table
    }()

    /// Whether `trace` may run at `origin` for this processor (model, rounding mode, lines).
    private static func usable(_ trace: CompiledTrace, _ cpu: inout i860Xp, _ first: FetchedPair) -> Bool {
        TraceRunner.matches(trace, &cpu, first: first)
    }

    /// A trace at `origin` whose lines all match the cache, compiling one if none does.
    func trace(_ cpu: inout i860Xp, at origin: UInt32, first: FetchedPair) -> CompiledTrace? {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        let slot = Int(truncatingIfNeeded: origin >> 2) & (Self.recentSlots - 1)
        let seen = recent[slot]
        if seen.origin == origin && seen.pair == first.pair {
            guard let held = seen.trace else {                             // refused here before
                TraceRunner.note(&cpu, origin, nil)
                return nil
            }
            let trace = held.takeUnretainedValue()
            if Self.usable(trace, &cpu, first) {
                counted()
                TraceRunner.note(&cpu, origin, trace)
                return trace
            }
        }
        if let known = traces[origin] {
            for trace in known where Self.usable(trace, &cpu, first) {
                recent[slot] = Recent(origin: origin, pair: first.pair, trace: .passUnretained(trace))
                counted()
                TraceRunner.note(&cpu, origin, trace)
                return trace
            }
        }
        let refusal = Refusal(origin: origin, pair: first.pair)
        if refused.contains(refusal) {
            recent[slot] = Recent(origin: origin, pair: first.pair, trace: nil)
            TraceRunner.note(&cpu, origin, nil)
            return nil
        }
        makeRoom()
        guard let made = TraceCompiler.compile(&cpu, at: origin, first: first, mutation: mutation,
                                               payingOnly: payingOnly) else {
            refused.insert(refusal)
            recent[slot] = Recent(origin: origin, pair: first.pair, trace: nil)
            TraceRunner.note(&cpu, origin, nil)
            return nil
        }
        traces[origin] = Array((traces[origin] ?? []).suffix(Self.perAddress - 1)) + [made]
        // Kept alive for the process (by the registry, or here when it is full), like its native
        // code, so `recent` and cache lines may name it unretained.
        made.table = handle
        made.number = TraceRegistry.register(made)
        if made.number == 0 { _ = Unmanaged.passRetained(made) }
        recent[slot] = Recent(origin: origin, pair: first.pair, trace: .passUnretained(made))
        counted()
        TraceRunner.note(&cpu, origin, made)
        return made
    }
}

extension i860Xp {
    /// Runs native integer traces with interpreter callbacks for memory and FP words.
    /// On by default; the result is always exactly what the interpreter would have produced.
    public var compilesTraces: Bool {
        get { traceTable != 0 }
        set { traceTable = newValue ? (traceTable != 0 ? traceTable : TraceTable.shared.handle) : 0 }
    }
}

@usableFromInline enum TraceRunner {
    /// Called by the run loop for a cached line in a quiet processor's cycle. `.ran`: the trace
    /// ran and every cycle it covered is finished. `.branched`, `.chores`: the last cycle owes
    /// the end-of-cycle chores, as the interpreter's would. Specialized in the run loop, so the
    /// interpreter work a trace returns for (loads, stores, callback FP, bus-cycle polls) is
    /// done for the board's own bus type with direct calls; the trace is entered again after it.
    @inlinable static func run<Bus: i860XpBus>(_ cpu: inout i860Xp, _ line: FetchedPair, from origin: UInt32,
                                             budget: UInt64, memory: inout Bus) -> TraceRun {
        guard let trace = prepare(&cpu, line, from: origin, budget: budget) else { return .declined }
        // aux: psr (0), epsr (1), branch target/slot (9, 10), bla's LCC (26).
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 32) { aux in
            load(&cpu, trace, aux)
            let (entry, services, mutation) = trace._withUnsafeGuaranteedRef { ($0.entry, $0.serviceTable, $0.mutation) }
            var request = call(&cpu, entry, aux, resume: 0)
            while request != 0 {
                // Back from the trace for one service, psr and epsr passed through aux.
                let service = services[Int(request) - 1]
                cpu.c[1] = aux[0]
                cpu.c[5] = aux[1]
                var stop: UInt32 = 0
                cpu.completion = .sequential
                cpu.pc = service.address
                if service.opword >> 26 == 0x12, let mutation,
                   [.fpCallbackSkipped, .fpCallbackStateLost, .fpCallbackUsesNearest].contains(mutation) {
                    let saved = cpu
                    if mutation == .fpCallbackUsesNearest { cpu.c[4] &= ~UInt32(0xC) }
                    if mutation != .fpCallbackSkipped {
                        Dispatcher.runQuiet(&cpu, service.opword, memory: &memory)
                    }
                    if mutation == .fpCallbackStateLost {
                        cpu.adder = saved.adder
                        cpu.multiplier = saved.multiplier
                        cpu.c[4] = saved.c[4]
                    } else if mutation == .fpCallbackUsesNearest {
                        cpu.c[4] = (cpu.c[4] & ~UInt32(0xC)) | (saved.c[4] & 0xC)
                    }
                } else {
                    Dispatcher.runQuiet(&cpu, service.opword, memory: &memory)
                }
                if cpu.completion.isTrap && mutation != .memoryTrapCountedPast {
                    stop = 1
                } else if service.kind == 1 {
                    cpu.pc = service.address &+ 4
                    if mutation != .busCycleNotPolled {
                        let outcome = Stepper.tracePoll(&cpu, faults: mutation != .busFaultNotTaken, memory: &memory)
                        if outcome != 0 { stop = outcome + 1 }
                    }
                }
                (aux[0], aux[1]) = (cpu.c[1], cpu.c[5])
                if stop != 0 { return stopped(&cpu, trace, aux, request, reason: stop) }
                request = call(&cpu, entry, aux, resume: request)
            }
            return complete(&cpu, trace, aux)
        }
    }

    /// The trace to run here, if one may: an aligned pc, a quiet processor, a compiled trace
    /// whose lines are cached, that fits the budget and whose FP entry state holds.
    @usableFromInline static func prepare(_ cpu: inout i860Xp, _ line: FetchedPair, from origin: UInt32,
                                          budget: UInt64) -> Unmanaged<CompiledTrace>? {
        #if arch(arm64) && canImport(Darwin)
        // A misaligned pc (left by bri) keeps its low bits as the interpreter steps; traces
        // compute exits from line addresses, so they leave such a pc to the interpreter.
        guard origin & 3 == 0, Stepper.isQuiet(&cpu) else { return nil }
        // The line names the trace last found here: no lock, no table.
        let named = line.trace, odd: UInt16 = origin & 4 != 0 ? 0x8000 : 0
        if named != 0, named & 0x8000 == odd, let held = TraceRegistry.slots[Int(named & 0x7FFF)] {
            let usable = held._withUnsafeGuaranteedRef { trace in
                trace.table == cpu.traceTable
                    && matches(trace, &cpu, first: line) && UInt64(trace.words) <= budget
            }
            if usable {
                TraceTable.at(cpu.traceTable).counted()
                return held
            }
        }
        guard let trace = TraceTable.at(cpu.traceTable).trace(&cpu, at: origin, first: line),
              UInt64(trace.words) <= budget else { return nil }
        return .passUnretained(trace)
        #else
        return nil
        #endif
    }

    /// Writes into the cached line at `origin` which trace was found there (if it has a number),
    /// or that none can be compiled there, so the run loop need not ask again.
    static func note(_ cpu: inout i860Xp, _ origin: UInt32, _ trace: CompiledTrace?) {
        let odd = origin & 4 != 0
        let change = { (line: inout FetchedPair) in
            if let trace {
                if trace.number != 0 { line.trace = trace.number | (odd ? 0x8000 : 0) }
            } else {
                line.lane |= odd ? 0x80 : 0x40
            }
        }
        let tag = Fetcher.granule(origin)
        cpu.wideCache?.annotate(tag, change)
    }

    /// Byte offset of the integer register file inside i860Xp.
    static let rOffset = MemoryLayout<i860Xp>.offset(of: \i860Xp.r)!

    @usableFromInline static func load(_ cpu: inout i860Xp, _ handle: Unmanaged<CompiledTrace>,
                                       _ aux: UnsafeMutableBufferPointer<UInt32>) {
        aux[0] = cpu.c[1]
        aux[1] = cpu.c[5]
        (aux[9], aux[10]) = (0, 0)
    }

    /// Enters the native code (from the top, or after service `resume`): 0 when it finished.
    @inlinable @inline(__always)
    static func call(_ cpu: inout i860Xp, _ entry: CompiledTrace.Entry, _ aux: UnsafeMutableBufferPointer<UInt32>,
                     resume: UInt32) -> UInt32 {
        withUnsafeMutablePointer(to: &cpu) { entry(UnsafeMutableRawPointer($0), UnsafeMutableRawPointer(aux.baseAddress!), resume) }
    }

    /// The trace stopped at a service (1 trapped, 2 interrupted, 3 attention).
    @usableFromInline static func stopped(_ cpu: inout i860Xp, _ handle: Unmanaged<CompiledTrace>,
                                          _ aux: UnsafeMutableBufferPointer<UInt32>, _ request: UInt32,
                                          reason: UInt32) -> TraceRun {
        let trace = handle.takeUnretainedValue()
        let stop = MemoryStop(reason: MemoryStop.Reason(rawValue: Int(reason) - 1)!,
                              index: trace.services[Int(request) - 1].index)
        cpu.c[1] = aux[0]
        cpu.c[5] = aux[1]
        return finish(&cpu, trace, stop)
    }

    /// The trace ran to its end.
    @usableFromInline static func complete(_ cpu: inout i860Xp, _ handle: Unmanaged<CompiledTrace>,
                                           _ aux: UnsafeMutableBufferPointer<UInt32>) -> TraceRun {
        handle._withUnsafeGuaranteedRef { completed(&cpu, $0, aux) }
    }

    static func completed(_ cpu: inout i860Xp, _ trace: CompiledTrace, _ aux: UnsafeMutableBufferPointer<UInt32>) -> TraceRun {
        cpu.c[1] = aux[0]
        cpu.c[5] = aux[1]
        guard let slot = trace.slot else {
            cpu.executed &+= UInt64(trace.words)
            let lines = trace.lineTable
            for k in 1..<lines.count { _ = Fetcher.cachedLine(&cpu, at: lines[k].tag) }
            cpu.pc = lines[lines.count - 1].tag &+ 8
            return .ran
        }
        // A delayed branch: aux[9] is where it went, aux[10] whether its slot ran. A slot
        // that did not run was not fetched, so a line holding only the slot is not looked up.
        let ran = aux[10] != 0
        cpu.executed &+= UInt64(ran ? trace.words : trace.words - 1)
        let lines = trace.lineTable
        let looked = ran || slot & 4 != 0 ? lines.count : lines.count - 1
        for k in 1..<max(1, looked) { _ = Fetcher.cachedLine(&cpu, at: lines[k].tag) }
        cpu.pc = aux[9]
        cpu.completion = .transferred
        return .branched
    }

    // Callbacks leave pipeline and floating-point status directly in the processor.


    /// Why a trace with loads and stores stopped early, and at which word.
    struct MemoryStop {
        enum Reason: Int { case trapped, interrupted, attention }
        let reason: Reason
        let index: Int
    }

    /// Counts and cache lookups up to the stopping word, then what the interpreter does next.
    static func finish(_ cpu: inout i860Xp, _ trace: CompiledTrace, _ stop: MemoryStop) -> TraceRun {
        cpu.executed &+= UInt64(stop.index + 1)
        let line = trace.lines.firstIndex { $0.tag == Fetcher.granule(trace.addresses[stop.index]) }!
        if line >= 1 { for later in trace.lines[1...line] { _ = Fetcher.cachedLine(&cpu, at: later.tag) } }
        switch stop.reason {
        case .trapped:
            cpu.enterTrap(trace.addresses[stop.index])
            return .chores
        case .interrupted:
            return .ran
        case .attention:                                   // pc is already the next cycle's
            return .ran
        }
    }

    /// Every line after the first is still in the cache with the words it was compiled from.
    static func matches(_ trace: CompiledTrace, _ cpu: inout i860Xp, first: FetchedPair) -> Bool {
        let lines = trace.lineTable
        guard lines[0].pair == first.pair else { return false }
        for k in 1..<lines.count where peek(&cpu, lines[k].tag)?.pair != lines[k].pair { return false }
        return true
    }

    /// A cached line without making it the most recent.
    static func peek(_ cpu: inout i860Xp, _ tag: UInt32) -> FetchedPair? {
        cpu.wideCache?.lookup(tag)   // hits do not reorder its sets
    }

    // FP entry state is checked by the interpreter callback, not by the trace.

}

@usableFromInline enum TraceCompiler {
    /// What the compiler can translate: the register-only integer opcodes, and pfadd.ss,
    /// pfsub.ss and pfmul.ss with P set and D clear.
    static func compiles(_ word: UInt32) -> Bool {
        let opcode = word >> 26
        if opcode == 0x12 {
            if [0x430, 0x431, 0x420].contains(word & 0x7FF) { return true }
            // .dd forms with even registers, so each pair is fN, fN+1 inside the file.
            let fields = InstructionWord(word)
            return [0x5B0, 0x5B1, 0x5A0].contains(word & 0x7FF)
                && (fields.source1 | fields.source2 | fields.destination) & 1 == 0
        }
        switch opcode {
        case 0x20...0x2C, 0x2E, 0x2F: return true
        case 0x30, 0x31, 0x33, 0x34, 0x35, 0x37, 0x38, 0x39, 0x3B, 0x3C, 0x3D, 0x3F: return true
        default: return false
        }
    }

    /// Loads and stores run by the interpreter through the callback: ld.x, st.x, fld, fst and
    /// pfld. fld/fst/pfld are not lane words, but in a quiet processor their cycle's chores
    /// reduce to the INT-pin poll (no D bit, no KNF skip, no lock), as for ld.x and st.x; they
    /// read and write the f file in memory, which the native FP code also keeps there, and pfld's
    /// load pipe and fsr LRP are touched by nothing else in a trace.
    static func accesses(_ word: UInt32) -> Bool {
        [0x00, 0x01, 0x04, 0x05, 0x03, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x18, 0x19].contains(word >> 26)
    }

    // Callback FP uses the interpreter's precision and pipeline state.

    /// The delayed branches that may close a trace: br, bla, bc.t and bnc.t.
    static func closes(_ word: UInt32) -> Bool { [0x1A, 0x2D, 0x1D, 0x1F].contains(word >> 26) }

    /// A delay slot the trace can hold: any compiled word behind br and bla, which always run
    /// it; behind bc.t and bnc.t, which may skip it, an integer word (so the FP pipes and fsr SE
    /// do not depend on the branch).
    static func fitsSlot(_ slot: UInt32, of branch: UInt32) -> Bool {
        guard compiles(slot) else { return false }
        return [0x1A, 0x2D].contains(branch >> 26) || slot >> 26 != 0x12
    }

    static func compile(_ cpu: inout i860Xp, at origin: UInt32, first: FetchedPair, mutation: TraceMutation?,
                        payingOnly: Bool = false) -> CompiledTrace? {
        #if arch(arm64) && canImport(Darwin)
        var lines: [(tag: UInt32, pair: UInt64)] = []
        var words: [UInt32] = []
        var line = Optional(first)
        var tag = first.address
        var branch: (word: UInt32, address: UInt32)?
        var addresses: [UInt32] = []
        scan: while let current = line, lines.count < TraceTable.longest {
            let entered = lines.isEmpty && origin & 4 != 0
            let these = entered ? [UInt32(truncatingIfNeeded: current.pair >> 32)]
                                : [UInt32(truncatingIfNeeded: current.pair), UInt32(truncatingIfNeeded: current.pair >> 32)]
            let start = entered ? tag | 4 : tag
            var taken: [UInt32] = []
            for (k, word) in these.enumerated() {
                if word >> 26 == 0x12 && word & Consts.dualBit == 0 {
                    taken.append(word)
                    continue
                }
                if compiles(word) {
                    taken.append(word)
                    continue
                }
                if accesses(word) {
                    taken.append(word)
                    continue
                }
                // A closing delayed branch ends the trace with its slot, in this line or the next.
                let address = start &+ UInt32(k) * 4
                guard closes(word) else { break scan }
                var slotLine: (tag: UInt32, pair: UInt64)?
                let slotWord: UInt32
                if address & 4 == 0 {
                    slotWord = UInt32(truncatingIfNeeded: current.pair >> 32)
                } else {
                    guard lines.count + 2 <= TraceTable.longest, let next = TraceRunner.peek(&cpu, tag &+ 8) else { break scan }
                    slotWord = UInt32(truncatingIfNeeded: next.pair)
                    slotLine = (tag &+ 8, next.pair)
                }
                guard fitsSlot(slotWord, of: word) else { break scan }
                lines.append((tag, current.pair))
                if let slotLine { lines.append(slotLine) }
                words += taken + [word, slotWord]
                addresses += (0..<taken.count).map { start &+ UInt32($0) * 4 } + [address, address &+ 4]
                branch = (word, address)
                break scan
            }
            lines.append((tag, current.pair))
            words += taken
            addresses += (0..<taken.count).map { start &+ UInt32($0) * 4 }
            if taken.count < these.count { break }
            tag &+= 8
            line = TraceRunner.peek(&cpu, tag)
        }
        guard words.count >= TraceTable.shortest, let arena = TraceArena.shared else { return nil }
        var generator = TraceGenerator(words: words, branchAddress: branch?.address,
                                       addresses: addresses, mutation: mutation)
        generator.generate()
        // A short trace, or one that is mostly round trips to the interpreter, runs slower than
        // the interpreter (TraceTable.entryCost, serviceCost).
        let served = generator.services.count
        let cost = TraceTable.entryCost + TraceTable.serviceCost * served
        guard !payingOnly || words.count - served >= cost else { return nil }
        guard let code = arena.install(generator.assembler.code) else { return nil }
        return CompiledTrace(entry: unsafeBitCast(code, to: CompiledTrace.Entry.self), lines: lines, words: words.count,
                             slot: branch.map { $0.address &+ 4 }, addresses: addresses, opwords: words,
                             services: generator.services, mutation: mutation)
        #else
        return nil
        #endif
    }
}

#if arch(arm64) && canImport(Darwin)

/// Executable memory for traces: one MAP_JIT region shared by every processor, written with
/// this thread's write protection lifted. Code once installed stays for the process's life
/// (another thread may be running it); when the region is full nothing more is compiled.
/// Code is position independent, so an identical trace (the same words compiled again, by
/// another table or after a table forgot) reuses what is installed instead of growing the region.
final class TraceArena: @unchecked Sendable {
    static let shared = TraceArena()

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    /// Reserved address space; pages are only touched as code is written.
    private let capacity = 256 << 20
    private let memory: UnsafeMutableRawPointer
    private var used = 0
    private var installed: [[UInt32]: UnsafeRawPointer] = [:]

    init?() {
        guard let region = mmap(nil, capacity, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0),
              region != MAP_FAILED else { return nil }
        memory = region
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    func install(_ code: [UInt32]) -> UnsafeRawPointer? {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        if let known = installed[code] { return known }
        let bytes = code.count * 4
        guard used + bytes <= capacity else { return nil }
        let target = memory + used
        pthread_jit_write_protect_np(0)
        code.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        pthread_jit_write_protect_np(1)
        invalidateInstructionCache(target, bytes)
        used += bytes
        installed[code] = UnsafeRawPointer(target)
        return UnsafeRawPointer(target)
    }
}

/// The A64 encodings traces use. Register numbers are host register numbers.
struct TraceAssembler {
    static let eq: UInt32 = 0, ne: UInt32 = 1, hs: UInt32 = 2, lo: UInt32 = 3, vs: UInt32 = 6
    static let ge: UInt32 = 10, lt: UInt32 = 11
    var code: [UInt32] = []

    mutating func emit(_ word: UInt32) { code.append(word) }
    mutating func ldrW(_ t: UInt32, _ n: UInt32, _ offset: UInt32) { emit(0xB940_0000 | (offset / 4) << 10 | n << 5 | t) }
    mutating func strW(_ t: UInt32, _ n: UInt32, _ offset: UInt32) { emit(0xB900_0000 | (offset / 4) << 10 | n << 5 | t) }
    mutating func movz(_ d: UInt32, _ imm: UInt32, shift: UInt32) { emit(0x5280_0000 | shift << 21 | (imm & 0xFFFF) << 5 | d) }
    mutating func movk(_ d: UInt32, _ imm: UInt32, shift: UInt32) { emit(0x7280_0000 | shift << 21 | (imm & 0xFFFF) << 5 | d) }
    mutating func move(_ d: UInt32, _ value: UInt32) {
        movz(d, value, shift: 0)
        if value >> 16 != 0 { movk(d, value >> 16, shift: 1) }
    }
    mutating func addsW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x2B00_0000 | m << 16 | n << 5 | d) }
    mutating func subsW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x6B00_0000 | m << 16 | n << 5 | d) }
    mutating func cmpZero(_ n: UInt32) { emit(0x7100_001F | n << 5) }
    mutating func andW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x0A00_0000 | m << 16 | n << 5 | d) }
    /// d = n & ~m
    mutating func bicW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x0A20_0000 | m << 16 | n << 5 | d) }
    mutating func orrW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x2A00_0000 | m << 16 | n << 5 | d) }
    mutating func eorW(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x4A00_0000 | m << 16 | n << 5 | d) }
    mutating func lslv(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x1AC0_2000 | m << 16 | n << 5 | d) }
    mutating func lsrv(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x1AC0_2400 | m << 16 | n << 5 | d) }
    mutating func asrv(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x1AC0_2800 | m << 16 | n << 5 | d) }
    mutating func lsrvX(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0x9AC0_2400 | m << 16 | n << 5 | d) }
    /// xd = xn | xm << 32
    mutating func orrHighX(_ d: UInt32, _ n: UInt32, _ m: UInt32) { emit(0xAA00_0000 | m << 16 | 32 << 10 | n << 5 | d) }
    mutating func cset(_ d: UInt32, _ condition: UInt32) { emit(0x1A9F_07E0 | (condition ^ 1) << 12 | d) }
    mutating func ubfx(_ d: UInt32, _ n: UInt32, lsb: UInt32, width: UInt32) {
        emit(0x5300_0000 | lsb << 16 | (lsb + width - 1) << 10 | n << 5 | d)
    }
    mutating func bfi(_ d: UInt32, _ n: UInt32, lsb: UInt32, width: UInt32) {
        emit(0x3300_0000 | ((32 - lsb) & 31) << 16 | (width - 1) << 10 | n << 5 | d)
    }
    mutating func ret() { emit(0xD65F_03C0) }
    /// csel wd, wn, wm, condition
    mutating func csel(_ d: UInt32, _ n: UInt32, _ m: UInt32, _ condition: UInt32) {
        emit(0x1A80_0000 | m << 16 | condition << 12 | n << 5 | d)
    }
    /// cbz / cbnz wt with the offset filled in later by `patch`; returns where it sits.
    mutating func compareBranchPlaceholder(_ t: UInt32, nonZero: Bool) -> Int {
        emit((nonZero ? 0x3500_0000 : 0x3400_0000) | t)
        return code.count - 1
    }
    mutating func branchPlaceholder() -> Int {
        emit(0x1400_0000)
        return code.count - 1
    }
    /// Points the placeholder at `at` to the instruction at `target`.
    mutating func patch(_ at: Int, to target: Int) {
        let distance = UInt32(bitPattern: Int32(target - at))
        if code[at] >> 26 == 0x05 { code[at] |= distance & 0x03FF_FFFF } else { code[at] |= (distance & 0x7FFFF) << 5 }
    }

    /// Points the placeholder at `at` the current end of the code.
    mutating func patch(_ at: Int) {
        let distance = UInt32(bitPattern: Int32(code.count - at))
        if code[at] >> 26 == 0x05 { code[at] |= distance & 0x03FF_FFFF } else { code[at] |= (distance & 0x7FFFF) << 5 }
    }
}

/// Turns a trace's words into a leaf function with resumable interpreter services.
/// x0 r file, x2 aux; w3 psr, w4 epsr, w5/w6 operands, w7 result, w8 flag.
struct TraceGenerator {
    let words: [UInt32]
    let mutation: TraceMutation?
    var assembler = TraceAssembler()
    let branchAddress: UInt32?
    let addresses: [UInt32]

    init(words: [UInt32], branchAddress: UInt32? = nil, addresses: [UInt32], mutation: TraceMutation?) {
        self.addresses = addresses
        self.words = words
        self.branchAddress = branchAddress
        self.mutation = mutation
    }

    private static let psr: UInt32 = 3, epsr: UInt32 = 4, a: UInt32 = 5, b: UInt32 = 6, result: UInt32 = 7, flag: UInt32 = 8

    /// Service n returns n + 1 and resumes by entering with n + 1.
    private(set) var services: [(kind: UInt32, index: Int)] = []
    private var resumes: [Int] = []

    mutating func generate() {
        // (x0 processor, x1 aux, w2 resume) -> w0 (0 finished, else a service).
        let r = UInt32(TraceRunner.rOffset)
        precondition(r < 4096)
        assembler.emit(0x2A02_03EF)                                  // mov w15, w2
        assembler.emit(0xAA01_03E2)                                  // mov x2, x1
        assembler.emit(0x9100_0000 | r << 10)                        // add x0, x0, #r
        assembler.ldrW(Self.psr, 2, 0)
        assembler.ldrW(Self.epsr, 2, 4)
        var dispatch: [Int] = []
        let serviceCount = countServices()
        if serviceCount > 0 {
            let start = assembler.compareBranchPlaceholder(15, nonZero: false)
            assembler.emit(0x1000_0070)                              // adr x16, table
            assembler.emit(0x8B2F_4A10)                              // add x16, x16, w15, uxtw #2
            assembler.emit(0xD61F_0200)                              // br x16
            for _ in 0...serviceCount { dispatch.append(assembler.branchPlaceholder()) }
            assembler.patch(start)
            assembler.patch(dispatch[0])
        }
        let body = branchAddress == nil ? words.count : words.count - 2
        for index in 0..<body { emitWord(index) }
        if let address = branchAddress {
            closingBranch(words[body], at: address) { $0.emitWord(body + 1) }
        }
        saveState()
        assembler.emit(0x5280_0000)                                  // mov w0, #0
        assembler.ret()
        precondition(resumes.count == serviceCount)
        for (placeholder, target) in zip(dispatch.dropFirst(), resumes) { assembler.patch(placeholder, to: target) }
    }

    private func countServices() -> Int {
        let body = branchAddress == nil ? words.count : words.count - 2
        func serves(_ word: UInt32) -> Bool { TraceCompiler.accesses(word) || word >> 26 == 0x12 }
        var count = words[..<body].filter(serves).count
        if branchAddress != nil && serves(words[body + 1]) { count += 1 }
        return count
    }

    private mutating func saveState() {
        assembler.strW(Self.psr, 2, 0)
        assembler.strW(Self.epsr, 2, 4)
    }

    private mutating func serve(kind: UInt32, index: Int) {
        services.append((kind, index))
        saveState()
        assembler.move(0, UInt32(services.count))
        assembler.ret()
        resumes.append(assembler.code.count)
    }

    private mutating func emitWord(_ index: Int) {
        let word = words[index]
        let polls = TraceCompiler.accesses(word)
        if polls || word >> 26 == 0x12 {
            return serve(kind: polls || mutation == .fpCallbackPolls ? 1 : 0, index: index)
        }
        integer(word)
    }



    // MARK: the closing branch

    /// Leaves the next pc in aux[9] and whether the slot ran in aux[10] (ControlTransfers.swift:
    /// br and bla always run the slot, bla updates its counter before it and branches on the
    /// LCC an earlier bla left; bc.t and bnc.t run it only when taken, else skip past it).
    private mutating func closingBranch(_ word: UInt32, at address: UInt32, slot: (inout TraceGenerator) -> Void) {
        let fields = InstructionWord(word)
        let past = address &+ 8
        func land(_ target: UInt32, ran: Bool) {
            assembler.move(9, target)
            assembler.strW(9, 2, 36)
            if ran { assembler.move(9, 1); assembler.strW(9, 2, 40) } else { assembler.strW(31, 2, 40) }
        }
        switch word >> 26 {
        case 0x1A:
            slot(&self)
            land(fields.longTarget(at: address), ran: true)
        case 0x2D:
            loadR(Self.a, fields.source1)
            loadR(Self.b, fields.source2)
            assembler.addsW(Self.result, Self.b, Self.a)
            assembler.cset(15, TraceAssembler.ge)                    // the LCC this bla leaves
            assembler.strW(15, 2, 104)                               // kept in aux[26] across the slot
            if fields.source2 != 0 { assembler.strW(Self.result, 0, UInt32(fields.source2) * 4) }
            slot(&self)
            assembler.ldrW(15, 2, 104)
            assembler.ubfx(Self.flag, Self.psr, lsb: 3, width: 1)    // the LCC it branches on
            assembler.move(9, fields.shortTarget(at: address))
            assembler.move(10, past)
            assembler.cmpZero(mutation == .loopConditionNew ? 15 : Self.flag)
            assembler.csel(9, 9, 10, TraceAssembler.ne)
            assembler.strW(9, 2, 36)
            assembler.move(9, 1)
            assembler.strW(9, 2, 40)
            assembler.bfi(Self.psr, 15, lsb: 3, width: 1)
        default:
            let wanted = word >> 26 == 0x1D
            assembler.ubfx(Self.flag, Self.psr, lsb: 2, width: 1)
            let skip = assembler.compareBranchPlaceholder(Self.flag, nonZero: wanted == (mutation == .branchSenseInverted))
            slot(&self)
            land(fields.longTarget(at: address), ran: true)
            let done = assembler.branchPlaceholder()
            assembler.patch(skip)
            land(past, ran: mutation == .skippedSlotCounted)
            assembler.patch(done)
        }
    }

    // MARK: integer

    private mutating func loadR(_ t: UInt32, _ index: Int) { assembler.ldrW(t, 0, UInt32(index) * 4) }

    private mutating func storeResult(_ word: UInt32) {
        let d = InstructionWord(word).destination
        if d != 0 { assembler.strW(Self.result, 0, UInt32(d) * 4) }
    }

    private mutating func setCC(_ condition: UInt32) {
        assembler.cset(Self.flag, condition)
        assembler.bfi(Self.psr, Self.flag, lsb: 2, width: 1)
    }

    private mutating func setOF(_ condition: UInt32) {
        if mutation == .overflowDropped && condition == TraceAssembler.vs { return }
        assembler.cset(Self.flag, condition)
        assembler.bfi(Self.epsr, Self.flag, lsb: 24, width: 1)
    }

    private mutating func integer(_ word: UInt32) {
        let fields = InstructionWord(word)
        let opcode = word >> 26
        let asm = TraceAssembler.self
        if opcode == 0x2C {
            // shrd: low word of r[src1]:r[src2] shifted right by psr SC.
            loadR(Self.a, fields.source1)
            loadR(Self.b, fields.source2)
            assembler.ubfx(Self.flag, Self.psr, lsb: 17, width: 5)
            assembler.orrHighX(Self.result, Self.b, Self.a)
            assembler.lsrvX(Self.result, Self.result, Self.flag)
            return storeResult(word)
        }
        if opcode >= 0x30 {
            // Logical: register, low constant (zero-extended) or high constant as src1.
            switch opcode & 3 {
            case 0: loadR(Self.a, fields.source1)
            case 1: assembler.move(Self.a, word & 0xFFFF)
            default: assembler.move(Self.a, (word & 0xFFFF) << 16)
            }
            loadR(Self.b, fields.source2)
            switch opcode >> 2 & 3 {
            case 0: assembler.andW(Self.result, Self.a, Self.b)
            case 1: assembler.bicW(Self.result, Self.b, Self.a)
            case 2: assembler.orrW(Self.result, Self.a, Self.b)
            default: assembler.eorW(Self.result, Self.a, Self.b)
            }
            assembler.cmpZero(Self.result)
            setCC(mutation == .logicConditionInverted ? 1 : asm.eq)
            return storeResult(word)
        }
        // add/sub/shift: src1 is a register or the sign-extended constant (bit 26).
        if word & 0x0400_0000 != 0 { assembler.move(Self.a, fields.immediate) } else { loadR(Self.a, fields.source1) }
        loadR(Self.b, fields.source2)
        switch opcode >> 1 & 7 {
        case 0: // addu: OF and CC are the carry
            assembler.addsW(Self.result, Self.a, Self.b)
            setOF(asm.hs)
            setCC(mutation == .adduCarryIgnored ? asm.vs : asm.hs)
        case 1: // subu: OF is the borrow, CC its absence
            assembler.subsW(Self.result, Self.a, Self.b)
            setOF(asm.lo)
            setCC(asm.hs)
        case 2: // adds: CC is the sign of the exact sum
            assembler.addsW(Self.result, Self.a, Self.b)
            setOF(asm.vs)
            setCC(asm.lt)
        case 3: // subs: CC set when src2 > src1, signed
            assembler.subsW(Self.result, Self.a, Self.b)
            setOF(asm.vs)
            setCC(mutation == .subsUnsignedCondition ? asm.lo : asm.lt)
        case 4: assembler.lslv(Self.result, Self.b, Self.a)
        case 5: // shr records its count in psr SC
            assembler.ubfx(Self.flag, Self.a, lsb: 0, width: 5)
            if mutation != .shiftCountForgotten { assembler.bfi(Self.psr, Self.flag, lsb: 17, width: 5) }
            assembler.lsrv(Self.result, Self.b, Self.flag)
        default: assembler.asrv(Self.result, Self.b, Self.a)
        }
        storeResult(word)
    }

    // Floating-point instructions execute through the XP interpreter callback.
}

#endif
