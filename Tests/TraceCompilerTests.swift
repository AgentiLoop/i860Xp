import Foundation
import Testing
@testable import i860Xp

/// Native traces against the interpreter. Each program runs twice from the same state, once
/// with traces and once without, in the same uneven budgets, and the two must agree after
/// every call: architectural state, counters, the owed-exception record, the instruction
/// cache's lines (traces replay its LRU) and memory. Planted faults in the generated code
/// (TraceMutation) must each be caught by the same comparison.
@Suite struct TraceCompilerTests {

    struct Random {
        var state: UInt64
        mutating func next() -> UInt32 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: state >> 32)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt32(n)) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    }

    static func wideTags(_ cpu: i860Xp) -> [UInt32]? {
        guard let cache = cpu.wideCache else { return nil }
        return (0..<WideFetchCache.lineCount).map { cache.storage.tags[$0] }
    }

    /// Where the two runs first part, or nil.
    static func difference(_ a: i860Xp, _ b: i860Xp) -> String? {
        if !a.hasSameState(as: b) { return "state (pc \(a.pc) vs \(b.pc))" }
        if a.executed != b.executed { return "executed \(a.executed) vs \(b.executed)" }
        if a.adderFlags != b.adderFlags || a.multFlags != b.multFlags || a.owedReg != b.owedReg { return "owed record" }
        if a.multiplier.depth != b.multiplier.depth { return "multiplier depth" }
        if wideTags(a) != wideTags(b) { return "wide cache" }
        if a.c[.bear] != b.c[.bear] { return "bear" }
        if let left = a.wideCache, let right = b.wideCache {
            if left.storage.counter != right.storage.counter { return "cache replacement counter" }
            for index in 0..<WideFetchCache.lineCount * WideFetchCache.pairsPerLine {
                let (x, y) = (left.storage.pairs[index], right.storage.pairs[index])
                if x.address != y.address || x.pair != y.pair || x.lane & 0x3F != y.lane & 0x3F {
                    return "cache line \(index)"
                }
            }
            for line in 0..<WideFetchCache.lineCount where left.storage.physical[line] != right.storage.physical[line] {
                return "physical cache tag \(line)"
            }
        }
        return nil
    }

    // MARK: programs

    static let integerOpcodes: [UInt32] = [0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C,
                                           0x2E, 0x2F, 0x30, 0x31, 0x33, 0x34, 0x35, 0x37, 0x38, 0x39, 0x3B, 0x3C, 0x3D, 0x3F]
    static let edges: [UInt32] = [0, 1, 2, 31, 32, 0x7FFF, 0x8000, 0xFFFF, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x8000_0001]

    static func register(_ random: inout Random) -> Int { random.chance(70) ? random.below(6) : random.below(32) }

    static func integerWord(_ random: inout Random) -> UInt32 {
        let opcode = random.pick(integerOpcodes)
        let (s2, d) = (register(&random), register(&random))
        if opcode & 1 == 0 { return Asm.rrr(opcode, register(&random), s2, d) }
        let constant = random.chance(50) ? random.pick(edges) : random.next()
        return Asm.imm(opcode, Int(constant & 0xFFFF), s2, d)
    }

    static func fpWord(_ random: inout Random, doubles: Int = 0) -> UInt32 {
        let f = { (random: inout Random) in random.chance(60) ? random.below(6) : random.below(32) }
        let operation: UInt32 = random.pick([0x30, 0x31, 0x20])
        if doubles > 0 && random.below(100) < doubles {
            return Asm.fp(operation, f(&random) & ~1, f(&random) & ~1, f(&random) & ~1, Asm.piped | Asm.dd)
        }
        switch random.below(20) {
        case 0: return Asm.fp(operation, f(&random), f(&random), f(&random), 0)                       // scalar: drains
        case 1: return Asm.fp(operation, f(&random) & ~1, f(&random) & ~1, f(&random) & ~1, Asm.piped | Asm.dd)
        case 2: return Asm.fp(0x20, f(&random) & ~1, f(&random) & ~1, f(&random), Asm.piped | Asm.sd) // two-stage multiplier
        case 3: return Asm.fp(operation, f(&random), f(&random), f(&random), Asm.piped | Asm.dual)
        default: return Asm.fp(operation, f(&random), f(&random), f(&random), Asm.piped)
        }
    }

    /// Words the traces do not compile: memory, branches without a delay slot, transfers,
    /// fsr writes (rounding mode and FTE), bla loops and traps.
    static func otherWords(_ random: inout Random) -> [UInt32] {
        switch random.below(11) {
        case 0: return [Asm.ldl(0x4000 + 4 * random.below(64), 0, register(&random))]
        case 1: return [Asm.stl(register(&random), 0x4000 + 4 * random.below(64), 0)]
        case 2: return [Asm.bte(register(&random), register(&random), 1 + random.below(2))]
        case 3: return [random.chance(50) ? Asm.btne(register(&random), register(&random), 1) : Asm.long(0x1C + 2 * UInt32(random.below(2)), 1)]
        case 4: return [Asm.ixfr(register(&random), random.below(8))]
        case 5:
            let fsr: UInt32 = random.pick([0, 0, 0, 4, 8, 0xC, 0x20, 0x24, random.next() & 0x1EF])
            return [Asm.ori(Int(fsr), 0, 9), Asm.stc(9, .fsr)]
        case 6: return [Asm.fld(0x4000 + 4 * random.below(64), 0, random.below(8), size: 4)]
        case 7: return [Asm.bla(register(&random), register(&random), 1 + random.below(3)), integerWord(&random)]
        case 8, 9:   // bc.t / bnc.t with a real slot, often right after a CC-setting word
            let branch = random.chance(50) ? Asm.bct(1 + random.below(3)) : Asm.bnct(1 + random.below(3))
            return [integerWord(&random), branch, integerWord(&random)]
        default: return random.chance(20) ? [Asm.trap] : [Asm.nop]
        }
    }

    static func program(_ random: inout Random, fpShare: Int, otherShare: Int, doubles: Int = 0) -> [UInt32] {
        var words: [UInt32] = []
        let length = 6 + random.below(40)
        while words.count < length {
            switch random.below(100) {
            case ..<fpShare: words.append(fpWord(&random, doubles: doubles))
            case ..<(100 - otherShare): words.append(integerWord(&random))
            default: words += otherWords(&random)
            }
        }
        return words + [Asm.br(-words.count - 1), Asm.nop]
    }

    static func floatBits(_ random: inout Random) -> UInt32 {
        switch random.below(10) {
        case 0: return random.pick([0x7F80_0000, 0xFF80_0000, 0x7FC0_0001, 0x0000_0003, 0x8040_0000, 0, 0x8000_0000])
        case 1...3: return random.next()
        case 4: return random.pick([0x7F7F_FFFF, 0x0080_0000, 0x0080_0001, 0x3F80_0000])     // overflow and underflow edges
        default: return (Float(Int(random.next() % 2001) - 1000) / 8).bitPattern               // ordinary values
        }
    }

    // MARK: the comparison

    struct Outcome {
        var mismatch: String?
        var traces = 0
    }

    /// Both processors and their buses, kept on the heap: debug builds give every copy of an
    /// i860Xp its own stack slot, and the test threads' stacks are small.
    final class Twins: @unchecked Sendable {
        var reference: i860Xp, traced: i860Xp
        var bus: TestBus, tracedBus: TestBus

        init(_ code: [UInt32], _ random: inout Random, table: TraceTable) {
            (reference, bus) = machine(code)
            for index in 1..<32 { reference[r: index] = random.chance(40) ? random.pick(edges) : random.next() }
            for index in 2..<32 { reference[f: index] = floatBits(&random) }
            reference[.fsr] = random.chance(70) ? 0 : random.next() & 0x2C
            reference[.psr] = random.chance(30) ? Consts.psrIM : 0
            for index in 0..<64 { bus.writeLittleLong(floatBits(&random), at: 0x4000 + UInt32(index) * 4) }
            // Handler: skip the trapping instruction and return.
            bus.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
            (traced, tracedBus) = (reference, bus)
            traced.traceTable = table.handle
        }

        /// Runs both for `count` instructions with the INT pin at `pin`; the first difference.
        func run(_ count: Int, pin: Bool, checkMemory: Bool) -> String? {
            (bus.interruptRequest, tracedBus.interruptRequest) = (pin, pin)
            reference.run(memory: &bus, instructions: count)
            traced.run(memory: &tracedBus, instructions: count)
            if let found = TraceCompilerTests.difference(traced, reference) { return found }
            return checkMemory && bus.ram != tracedBus.ram ? "memory" : nil
        }
    }

    /// Runs `programs` random programs with and without traces and reports the first difference.
    static func compare(seed: UInt64, programs: Int, fpShare: Int, otherShare: Int = 12, doubles: Int = 0,
                        mutation: TraceMutation? = nil) -> Outcome {
        onLargeStack { comparing(seed: seed, programs: programs, fpShare: fpShare, otherShare: otherShare, doubles: doubles, mutation: mutation) }
    }

    /// Random programs reach chains of branches in delay slots, which the interpreter runs by
    /// recursion; in a debug build that outgrows a test thread's stack, so the work gets its own.
    static func onLargeStack<T>(_ work: @escaping () -> T) -> T {
        nonisolated(unsafe) var result: T?
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = work()
            finished.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        finished.wait()
        return result!
    }

    static func comparing(seed: UInt64, programs: Int, fpShare: Int, otherShare: Int, doubles: Int,
                          mutation: TraceMutation?) -> Outcome {
        var random = Random(state: seed)
        var outcome = Outcome()
        let table = TraceTable.make(mutation: mutation)
        programs: for _ in 0..<programs {
            let code = program(&random, fpShare: fpShare, otherShare: otherShare, doubles: doubles)
            let twins = Twins(code, &random, table: table)
            for call in 0..<30 {
                let count = random.chance(20) ? 1 + random.below(4) : 1 + random.below(300)
                if let found = twins.run(count, pin: random.chance(3), checkMemory: call == 29) {
                    outcome.mismatch = "\(found) in \(code.map { String($0, radix: 16) })"
                    break programs
                }
            }
        }
        outcome.traces = table.runs
        return outcome
    }

    // MARK: tests

    @Test func onByDefault() {
        var cpu = i860Xp()
        #expect(cpu.compilesTraces)
        cpu.compilesTraces = false
        #expect(!cpu.compilesTraces)
        cpu.compilesTraces = true
        #expect(cpu.compilesTraces)
        cpu.reset()                                   // the host's setting survives RESET
        #expect(cpu.compilesTraces)
        cpu.compilesTraces = false
        #expect(cpu.traceTable == 0)
    }

    @Test(arguments: [UInt64(0x1860_0001), 0x1860_0002, 0x1860_0003, 0x1860_0004])
    func integerTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.compare(seed: seed, programs: 150, fpShare: 0)
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 1_000)
    }

    @Test(arguments: [UInt64(0xF1_0001), 0xF1_0002, 0xF1_0003, 0xF1_0004])
    func floatingPointTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.compare(seed: seed, programs: 150, fpShare: 45)
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 500)
    }

    /// Long straight runs of the compiled subset only, so traces reach their full length and
    /// pipelines are erased over many pushes.
    @Test func longTracesMatchTheInterpreter() {
        let outcome = Self.compare(seed: 0x10_0000, programs: 120, fpShare: 50, otherShare: 2)
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 500)
    }

    /// Each planted fault must be detected, with bus-cycle faults exercised separately below.
    @Test(arguments: TraceMutation.allCases.filter {
        ![.busCycleNotPolled, .memoryTrapCountedPast, .fpCallbackPolls, .busFaultNotTaken, .fpCallbackUsesNearest].contains($0)
    })
    func plantedFaultsAreCaught(mutation: TraceMutation) {
        let seed = 0xBAD_0000 | UInt64(TraceMutation.allCases.firstIndex(of: mutation)!)
        let outcome = Self.compare(seed: seed, programs: 400, fpShare: 40, mutation: mutation)
        #expect(outcome.mismatch != nil, "\(mutation) went unnoticed")
        // The same programs without the fault agree, so it is the fault that was seen.
        let clean = Self.compare(seed: seed, programs: 400, fpShare: 40)
        #expect(clean.mismatch == nil, "\(clean.mismatch ?? "")")
    }

    /// Code changed in memory and the cache flushed between calls: traces are checked against
    /// the cache, so the old trace must not run over the new words.
    @Test func rewrittenCodeIsNotRunFromAnOldTrace() {
        var random = Random(state: 0xC0DE)
        let first = (0..<12).map { _ in Self.integerWord(&random) } + [Asm.br(-13), Asm.nop]
        let second = (0..<12).map { _ in Self.integerWord(&random) } + [Asm.br(-13), Asm.nop]
        var (reference, bus) = machine(first)
        for index in 1..<32 { reference[r: index] = random.next() }
        var (traced, tracedBus) = (reference, bus)
        let table = TraceTable.make()
        traced.traceTable = table.handle
        for round in 0..<6 {
            reference.run(memory: &bus, instructions: 200)
            traced.run(memory: &tracedBus, instructions: 200)
            #expect(Self.difference(traced, reference) == nil, "round \(round)")
            let next = round % 2 == 0 ? second : first
            bus.load(next, at: 0x1000)
            tracedBus.load(next, at: 0x1000)
            reference.flushFetchCache()
            traced.flushFetchCache()
        }
        #expect(table.runs > 0)
    }

    /// The noise fuzz (InstructionFuzzTests) through `run`, with and without traces.
    @Test func noiseRunsTheSameWithTraces() {
        for seed in UInt64(1)...24 {
            var source = InstructionFuzzTests.Source(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
            var bus = TestBus()
            for index in stride(from: 0, to: 1 << 18, by: 4) {
                withUnsafeBytes(of: source.next().bigEndian) { bus.ram.replaceSubrange(index..<index + 4, with: $0) }
            }
            var reference = i860Xp()
            reference.compilesTraces = false
            reference.reset()
            reference[.dirbase] = 0
            if seed & 1 == 0 { reference[.epsr] = reference[.epsr] | 0x0080_0000 }
            if seed & 2 == 0 { reference[.psr] = 1 << 4 }
            bus.interruptRequest = seed & 4 == 0
            reference.pc = (source.next() & 0x3_FFF8) | 0x1_0000
            for register in 1..<32 { reference[r: register] = source.next() }
            for register in 2..<32 { reference[f: register] = source.next() }
            var (traced, tracedBus) = (reference, bus)
            traced.compilesTraces = true
            for call in 0..<40 {
                let count = 1 + Int(source.next() % 100)
                reference.run(memory: &bus, instructions: count)
                traced.run(memory: &tracedBus, instructions: count)
                #expect(Self.difference(traced, reference) == nil, "seed \(seed) call \(call)")
            }
            #expect(bus.ram == tracedBus.ram, "seed \(seed)")
        }
    }

    /// The quiet-lane FP shape (QuietLaneFPTests): random FP escapes, adds and transfers.
    @Test func quietLaneFPShapeRunsTheSameWithTraces() {
        var random = Random(state: 0x860_0FF)
        let table = TraceTable.make()
        for _ in 0..<200 {
            var program: [UInt32] = []
            for _ in 0..<24 {
                switch random.below(4) {
                case 0, 1: program.append(0x12 << 26 | random.next() & 0x03FF_FDFF)
                case 2: program.append(Asm.addui(Int(random.next() & 0xFF), random.below(32), random.below(32)))
                default: program.append(Asm.ixfr(random.below(32), random.below(32)))
                }
            }
            program += [Asm.br(-program.count - 1), Asm.nop]
            var (reference, bus) = machine(program)
            for index in 2..<32 { reference[f: index] = random.next() }
            reference[.fsr] = random.next() & 0x2C
            bus.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
            var (traced, tracedBus) = (reference, bus)
            traced.traceTable = table.handle
            reference.run(memory: &bus, instructions: 600)
            traced.run(memory: &tracedBus, instructions: 600)
            #expect(Self.difference(traced, reference) == nil, "program \(program.map { String($0, radix: 16) })")
        }
        #expect(table.runs > 0)
    }

    /// A counted loop closed by bla, and one closed by bc.t on a compare, each a single trace
    /// per pass: the table runs once per iteration and the result matches the interpreter.
    @Test(arguments: [false, true]) func loopsRunAsOneTracePerPass(conditional: Bool) {
        // r5 = -1 step, r4 = iterations; body adds and shifts; bla/bc.t closes it.
        let closing: [UInt32] = conditional
            ? [Asm.addsi(-1, 4, 4), Asm.rrr(0x26, 0, 4, 0), Asm.bct(-7), Asm.addui(1, 9, 9)]  // subs r0,r4,r0: CC = r4 > 0
            : [Asm.nop, Asm.nop, Asm.bla(5, 4, -7), Asm.addui(1, 9, 9)]
        let setup = Asm.li(1000, 4) + [Asm.addsi(-1, 0, 5), Asm.bla(5, 4, 1), Asm.nop]
        let body = [Asm.addui(3, 6, 6), Asm.imm(0x29, 1, 6, 7), Asm.rrr(0x3C, 6, 7, 8), Asm.nop]
        let program = setup + body + closing + [Asm.br(-1), Asm.nop]
        var (reference, bus) = machine(program)
        var (traced, tracedBus) = (reference, bus)
        let table = TraceTable.make()
        traced.traceTable = table.handle
        reference.run(memory: &bus, instructions: 20_000)
        traced.run(memory: &tracedBus, instructions: 20_000)
        #expect(Self.difference(traced, reference) == nil)
        #expect(reference[r: 9] >= 998 && table.runs >= 998, "r9 \(reference[r: 9]) traces \(table.runs)")
    }

    /// A bus whose INT pin goes high on the `raiseAt`-th time it is looked at, so a trace that
    /// polls the pin less (or more) often than the interpreter takes the interrupt elsewhere.
    struct PollingBus: i860XpBus {
        final class Count: @unchecked Sendable { var polls = 0 }
        var memory = TestBus()
        let count = Count()
        let raiseAt: Int

        var interruptRequest: Bool {
            count.polls += 1
            return count.polls >= raiseAt
        }
        mutating func readByte(at address: UInt32) -> UInt8 { memory.readByte(at: address) }
        mutating func readWord(at address: UInt32) -> UInt16 { memory.readWord(at: address) }
        mutating func longRead(at address: UInt32) -> UInt32 { memory.longRead(at: address) }
        mutating func writeByte(_ value: UInt8, at address: UInt32) { memory.writeByte(value, at: address) }
        mutating func writeWord(_ value: UInt16, at address: UInt32) { memory.writeWord(value, at: address) }
        mutating func writeLong(_ value: UInt32, at address: UInt32) { memory.writeLong(value, at: address) }
        mutating func readBootByte(at address: UInt32) -> UInt8 { memory.readBootByte(at: address) }
    }

    /// After a trace closed by a delayed branch the INT pin is polled, as after the
    /// interpreter's branch cycle: the interrupt lands at the same instruction either way.
    @Test(arguments: [3, 17, 40, 101]) func theInterruptArrivesWhereTheInterpreterTakesIt(raiseAt: Int) {
        let program = Asm.li(500, 4) + [Asm.addsi(-1, 0, 5), Asm.bla(5, 4, 1), Asm.nop,
                                       Asm.addui(3, 6, 6), Asm.imm(0x29, 1, 6, 7), Asm.rrr(0x3C, 6, 7, 8), Asm.nop,
                                       Asm.nop, Asm.nop, Asm.bla(5, 4, -7), Asm.addui(1, 9, 9), Asm.br(-1), Asm.nop]
        let (cpu, plain) = machine(program)
        var reference = cpu
        reference[.psr] = Consts.psrIM
        var traced = reference
        traced.traceTable = TraceTable.make().handle
        var bus = PollingBus(memory: plain, raiseAt: raiseAt)
        var tracedBus = PollingBus(memory: plain, raiseAt: raiseAt)
        reference.run(memory: &bus, instructions: 3_000)
        traced.run(memory: &tracedBus, instructions: 3_000)
        #expect(Self.difference(traced, reference) == nil)
        #expect(reference[.psr] & Consts.psrIN != 0 && bus.count.polls == tracedBus.count.polls)
    }

    /// A small table fed many entry addresses forgets and starts again, staying bounded, and
    /// runs still match the interpreter across the forgetting.
    @Test func aFullTableForgetsAndStaysExact() {
        var random = Random(state: 0xF0_4637)
        let table = TraceTable.make(capacity: 24)
        for _ in 0..<60 {
            let code = Self.program(&random, fpShare: 20, otherShare: 12)
            let twins = Twins(code, &random, table: table)
            for call in 0..<10 {
                let found = twins.run(1 + random.below(300), pin: false, checkMemory: call == 9)
                #expect(found == nil, "\(found ?? "")")
            }
            let size = table.size
            #expect(size.traces + size.refused <= 24)
        }
        #expect(table.size.forgotten > 0 && table.runs > 0)
    }

    /// Mostly pfadd.dd, pfsub.dd and pfmul.dd: double-precision traces against the interpreter.
    @Test(arguments: [UInt64(0xDD_0001), 0xDD_0002, 0xDD_0003, 0xDD_0004])
    func doublePrecisionTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.compare(seed: seed, programs: 150, fpShare: 50, doubles: 90)
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 500)
    }

    /// A straight run of double adds and multiplies in a loop: after the first pass warms the
    /// pipes to double, every pass is one double trace, and the result matches.
    @Test func aDoubleLoopRunsAsTraces() {
        let body = [Asm.fp(0x30, 2, 4, 6, Asm.piped | Asm.dd), Asm.fp(0x20, 6, 8, 10, Asm.piped | Asm.dd),
                    Asm.fp(0x31, 10, 2, 12, Asm.piped | Asm.dd), Asm.fp(0x30, 12, 12, 12, Asm.piped | Asm.dd),
                    Asm.fp(0x20, 4, 12, 12, Asm.piped | Asm.dd), Asm.addui(1, 9, 9)]
        let program = body + [Asm.br(-body.count - 1), Asm.nop]
        var (reference, bus) = machine(program)
        for (index, value) in [(2, 1.5), (4, -0.25), (8, 3.0)] as [(Int, Double)] {
            reference[f: index] = UInt32(truncatingIfNeeded: value.bitPattern)
            reference[f: index + 1] = UInt32(truncatingIfNeeded: value.bitPattern >> 32)
        }
        var (traced, tracedBus) = (reference, bus)
        let table = TraceTable.make()
        traced.traceTable = table.handle
        reference.run(memory: &bus, instructions: 8_000)
        traced.run(memory: &tracedBus, instructions: 8_000)
        #expect(Self.difference(traced, reference) == nil)
        #expect(table.runs >= 900 && traced.adder.exit.double && traced.multiplier.middle.double)
    }

    /// fsr SE from double operands at the edges of the format: denormals with a high or low
    /// fraction bit, infinities, NaNs, zeros of both signs, the smallest normal.
    @Test(arguments: [UInt64(0x0008_0000_0000_0000), 0x0000_0000_0000_0001, 0x7FF0_0000_0000_0000, 0x7FEF_FFFF_FFFF_FFFF,
                      0xFFF8_0000_0000_0001, 0x8000_0000_0000_0000, 0, 0x0010_0000_0000_0000, 0x3FF0_0000_0000_0000])
    func doubleSourceStatusMatchesAtTheEdges(bits: UInt64) {
        let program = [Asm.fp(0x30, 2, 4, 6, Asm.piped | Asm.dd), Asm.fp(0x20, 8, 4, 10, Asm.piped | Asm.dd),
                       Asm.fp(0x30, 4, 8, 12, Asm.piped | Asm.dd), Asm.addui(1, 9, 9), Asm.br(-5), Asm.nop]   // last FP word judges SE
        var (reference, bus) = machine(program)
        for (index, value) in [(2, 1.0.bitPattern), (4, bits), (8, 2.0.bitPattern)] {
            reference[f: index] = UInt32(truncatingIfNeeded: value)
            reference[f: index + 1] = UInt32(truncatingIfNeeded: value >> 32)
        }
        var (traced, tracedBus) = (reference, bus)
        let table = TraceTable.make()
        traced.traceTable = table.handle
        // A pass is six instructions: each run(6) starts with one interpreted cycle at $1000,
        // then (once the pipes hold doubles) the trace at $1008 ends the run, so SE is compared
        // straight after the trace; the odd budgets after that end inside the interpreter.
        for count in Array(repeating: 6, count: 12) + [7, 50, 13, 1] {
            reference.run(memory: &bus, instructions: count)
            traced.run(memory: &tracedBus, instructions: count)
            #expect(Self.difference(traced, reference) == nil, "after \(count)")
        }
        #expect(table.runs > 0)
    }

    /// Round down, up and chop with traps off, mostly FP in both widths: trace callbacks
    /// must preserve the interpreter's rounding. Operands are biased to the format's edges,
    /// where results cross zero, the least magnitude and the largest finite.
    @Test(arguments: [UInt32(1), 2, 3])
    func directedRoundingMatchesTheInterpreter(mode: UInt32) {
        let outcome = Self.onLargeStack { Self.directed(mode: mode, mutation: nil, programs: 150) }
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 500)
    }

    @Test(arguments: [UInt32(1), 2, 3])
    func directedFaultsAreCaught(mode: UInt32) {
        let outcome = Self.onLargeStack { Self.directed(mode: mode, mutation: .fpCallbackUsesNearest, programs: 150) }
        #expect(outcome.mismatch != nil, "nearest-rounding callback went unnoticed in mode \(mode)")
        let clean = Self.onLargeStack { Self.directed(mode: mode, mutation: nil, programs: 150) }
        #expect(clean.mismatch == nil, "\(clean.mismatch ?? "")")
    }

    static func directed(mode: UInt32, mutation: TraceMutation?, programs: Int) -> Outcome {
        var random = Random(state: 0xD1_0000 | UInt64(mode))
        var outcome = Outcome()
        let table = TraceTable.make(mutation: mutation)
        let edges: [UInt32] = [0x0000_0001, 0x8000_0001, 0x7F7F_FFFF, 0xFF7F_FFFF, 0x0080_0000, 0x3F80_0001, 0x3EAA_AAAB]
        programs: for _ in 0..<programs {
            let code = program(&random, fpShare: 70, otherShare: 4, doubles: random.chance(50) ? 90 : 0)
            let twins = Twins(code, &random, table: table)
            for index in 2..<32 where random.chance(30) {
                let bits = random.pick(edges) ^ (random.chance(50) ? 0x8000_0000 : 0)
                (twins.reference[f: index], twins.traced[f: index]) = (bits, bits)
            }
            (twins.reference[.fsr], twins.traced[.fsr]) = (mode << 2, mode << 2)
            for call in 0..<30 {
                if let found = twins.run(1 + random.below(300), pin: false, checkMemory: call == 29) {
                    outcome.mismatch = "\(found) in \(code.map { String($0, radix: 16) })"
                    break programs
                }
            }
        }
        outcome.traces = table.runs
        return outcome
    }

    /// A bus whose INT pin rises on the `pinAt`-th poll and which asks for attention after the
    /// `attentionAt`-th write, counting both, so traces must poll and stop exactly as the
    /// interpreter does.
    struct EventBus: i860XpBus {
        final class Counts: @unchecked Sendable { var polls = 0, writes = 0, faultChecks = 0 }
        var memory = TestBus()
        let counts = Counts()
        let pinAt: Int, attentionAt: Int
        /// The N11 asks for a bus fault on every poll; the `faultAt`-th ask reports one.
        var faultAt = Int.max

        mutating func takeBusFault() -> i860XpBusFault? {
            counts.faultChecks += 1
            return counts.faultChecks == faultAt ? i860XpBusFault(counts.faultChecks % 2 == 0 ? .bus : .parity, at: 0x4000) : nil
        }

        var interruptRequest: Bool { counts.polls += 1; return counts.polls >= pinAt }
        var needsAttention: Bool { counts.writes >= attentionAt }
        mutating func readByte(at address: UInt32) -> UInt8 { memory.readByte(at: address) }
        mutating func readWord(at address: UInt32) -> UInt16 { memory.readWord(at: address) }
        mutating func longRead(at address: UInt32) -> UInt32 { memory.longRead(at: address) }
        mutating func writeByte(_ value: UInt8, at address: UInt32) { counts.writes += 1; memory.writeByte(value, at: address) }
        mutating func writeWord(_ value: UInt16, at address: UInt32) { counts.writes += 1; memory.writeWord(value, at: address) }
        mutating func writeLong(_ value: UInt32, at address: UInt32) { counts.writes += 1; memory.writeLong(value, at: address) }
        mutating func readBootByte(at address: UInt32) -> UInt8 { memory.readBootByte(at: address) }
    }

    /// Loads and stores of every width, sometimes misaligned (a data-access trap the handler
    /// skips), between integer words.
    static func memoryProgram(_ random: inout Random, fpShare: Int = 0) -> [UInt32] {
        var words: [UInt32] = []
        while words.count < 8 + random.below(30) {
            // Base r10 is $4000 plus 0-3 (set per program), so wider accesses may be misaligned.
            let offset = 4 * random.below(64)
            if random.below(100) < fpShare {
                words.append(fpWord(&random, doubles: random.chance(30) ? 90 : 0))
                continue
            }
            switch random.below(8) {
            case 0: words.append(Asm.ldl(offset, 10, register(&random)))
            case 1: words.append(Asm.lds(offset, 10, register(&random)))
            case 2: words.append(Asm.ldb(offset, 10, register(&random)))
            case 3: words.append(Asm.stl(register(&random), offset, 10))
            case 4: words.append(Asm.sts(register(&random), offset, 10))
            case 5: words.append(Asm.stb(register(&random), offset, 10))
            case 6 where random.chance(60):
                // fld, fst and pfld of every width the N10 has, now and then autoincrementing.
                let size = random.pick([4, 8, 16])
                let f = random.below(32) & ~(size / 4 - 1)
                switch random.below(3) {
                case 0: words.append(Asm.fld(offset & ~(size - 1), 10, f, size: size, increment: random.chance(10)))
                case 1: words.append(Asm.fst(f, offset & ~(size - 1), 10, size: size))
                default: words.append(Asm.fld(offset & ~7, 10, f & ~1, size: random.chance(50) ? 4 : 8, piped: true))
                }
            default: words.append(integerWord(&random))
            }
        }
        return words + [Asm.br(-words.count - 1), Asm.nop]
    }

    static func memoryOutcome(seed: UInt64, programs: Int, mutation: TraceMutation?, fpShare: Int = 0,
                              model: i860XpModel = .n10) -> Outcome {
        var random = Random(state: seed)
        var outcome = Outcome()
        let table = TraceTable.make(mutation: mutation)
        for _ in 0..<programs {
            let code = memoryProgram(&random, fpShare: fpShare)
            var (reference, plain) = machine(code)
            if model == .n11 {
                reference.reset(interruptPin: false, model: .n11)
                reference.pc = 0x1000
                reference[.epsr] &= ~(Consts.epsrBEF | Consts.epsrPEF)   // bus errors may trap
                reference.bearRead = true
                if random.chance(25) { reference[.epsr] |= Consts.epsrPT }      // pipelined FP traps
            }
            for index in 2..<32 { reference[f: index] = floatBits(&random) }
            if fpShare > 0 && random.chance(40) { reference[.fsr] = UInt32(random.below(4)) << 2 }
            for index in 1..<32 { reference[r: index] = random.chance(40) ? random.pick(edges) : random.next() }
            reference[r: 10] = 0x4000 + (random.chance(40) ? UInt32(random.below(4)) : 0)
            reference[.psr] = random.chance(70) ? Consts.psrIM : 0
            for index in 0..<64 { plain.writeLittleLong(random.next(), at: 0x4000 + UInt32(index) * 4) }
            plain.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
            var traced = reference
            traced.traceTable = table.handle
            let (pinAt, attentionAt) = (2 + random.below(400), random.chance(50) ? 1 + random.below(300) : .max)
            var bus = EventBus(memory: plain, pinAt: pinAt, attentionAt: attentionAt)
            var tracedBus = EventBus(memory: plain, pinAt: pinAt, attentionAt: attentionAt)
            if model == .n11 && random.chance(60) { (bus.faultAt, tracedBus.faultAt) = Array(repeating: 2 + random.below(300), count: 2).pair }
            for _ in 0..<12 {
                let count = 1 + random.below(250)
                reference.run(memory: &bus, instructions: count)
                traced.run(memory: &tracedBus, instructions: count)
                var found = difference(traced, reference)
                if found == nil && bus.counts.faultChecks != tracedBus.counts.faultChecks { found = "fault checks" }
                if found == nil && (bus.counts.polls, bus.counts.writes) != (tracedBus.counts.polls, tracedBus.counts.writes) {
                    found = "polls \(bus.counts.polls) vs \(tracedBus.counts.polls), writes \(bus.counts.writes) vs \(tracedBus.counts.writes)"
                }
                if found == nil && bus.memory.ram != tracedBus.memory.ram { found = "memory" }
                if let found {
                    outcome.mismatch = "\(found) in \(code.map { String($0, radix: 16) })"
                    outcome.traces = table.runs
                    return outcome
                }
            }
        }
        outcome.traces = table.runs
        return outcome
    }

    @Test(arguments: [UInt64(0xAE_0001), 0xAE_0002, 0xAE_0003])
    func memoryTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.onLargeStack { Self.memoryOutcome(seed: seed, programs: 200, mutation: nil) }
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 1_000)
    }

    @Test(arguments: [TraceMutation.busCycleNotPolled, .memoryTrapCountedPast, .fpCallbackStateLost,
                      .fpCallbackPolls])
    func memoryFaultsAreCaught(mutation: TraceMutation) {
        let fp = [.fpCallbackStateLost, .fpCallbackPolls].contains(mutation) ? 35 : 0
        let outcome = Self.onLargeStack { Self.memoryOutcome(seed: 0xAE_0001, programs: 200, mutation: mutation, fpShare: fp) }
        #expect(outcome.mismatch != nil, "\(mutation) went unnoticed")
        let clean = Self.onLargeStack { Self.memoryOutcome(seed: 0xAE_0001, programs: 200, mutation: nil, fpShare: fp) }
        #expect(clean.mismatch == nil, "\(clean.mismatch ?? "")")
    }

    /// A copy loop of loads and stores closed by bla: one trace per pass, with the loads and
    /// stores inside it, and memory and registers as the interpreter leaves them.
    @Test func aCopyLoopRunsAsTraces() {
        let program = Asm.li(0x4000, 2) + Asm.li(99, 4) + [Asm.addsi(-1, 0, 5), Asm.bla(5, 4, 1), Asm.nop,
                       Asm.ldl(0, 2, 6), Asm.addui(1, 6, 6), Asm.stl(6, 0x400, 2), Asm.addui(4, 2, 2),
                       Asm.nop, Asm.nop, Asm.bla(5, 4, -7), Asm.addui(1, 9, 9), Asm.br(-1), Asm.nop]
        var (reference, bus) = machine(program)
        for index in 0..<128 { bus.writeLittleLong(UInt32(index * 3), at: 0x4000 + UInt32(index) * 4) }
        var (traced, tracedBus) = (reference, bus)
        let table = TraceTable.make()
        traced.traceTable = table.handle
        reference.run(memory: &bus, instructions: 2_000)
        traced.run(memory: &tracedBus, instructions: 2_000)
        #expect(Self.difference(traced, reference) == nil && bus.ram == tracedBus.ram)
        #expect(table.runs >= 95 && tracedBus.readLittleLong(at: 0x4400 + 50 * 4) == 151)
    }

    /// Two blocks 2 KB apart share every cache set, so each line lookup reorders its set. Traces
    /// stopped part-way by the pin or by attention must replay exactly the lookups made so far.
    @Test func earlyStopsReplayOnlyTheLinesReached() {
        let a = [Asm.ldl(0, 10, 3), Asm.addui(1, 3, 3), Asm.stl(3, 8, 10), Asm.ldl(4, 10, 4),
                 Asm.addui(2, 4, 4), Asm.stl(4, 12, 10), Asm.br(0x800 / 4 - 7), Asm.nop]
        let b = [Asm.ldl(16, 10, 5), Asm.addui(3, 5, 5), Asm.stl(5, 20, 10), Asm.ldl(24, 10, 6),
                 Asm.addui(4, 6, 6), Asm.stl(6, 28, 10), Asm.br(-(0x800 / 4) - 7), Asm.nop]
        for pinAt in stride(from: 3, to: 60, by: 4) {
            for attentionAt in [1, 2, 3, 5, 8, 13, Int.max] {
                var (reference, plain) = machine(a)
                plain.load(b, at: 0x1800)
                plain.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
                reference[r: 10] = 0x4000
                reference[.psr] = Consts.psrIM
                var traced = reference
                let table = TraceTable.make()
                traced.traceTable = table.handle
                var bus = EventBus(memory: plain, pinAt: pinAt, attentionAt: attentionAt)
                var tracedBus = EventBus(memory: plain, pinAt: pinAt, attentionAt: attentionAt)
                for count in [40, 7, 33, 100] {
                    reference.run(memory: &bus, instructions: count)
                    traced.run(memory: &tracedBus, instructions: count)
                    #expect(Self.difference(traced, reference) == nil, "pin \(pinAt) attention \(attentionAt) after \(count)")
                }
            }
        }
    }

    /// Loads, stores and pfadd/pfsub/pfmul (both widths, any rounding mode) in one trace, which
    /// may stop at a trapping access, a taken interrupt or attention between FP words.
    @Test(arguments: [UInt64(0xAF_0001), 0xAF_0002, 0xAF_0003])
    func mixedFPAndMemoryTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.onLargeStack { Self.memoryOutcome(seed: seed, programs: 200, mutation: nil, fpShare: 35) }
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 1_000)
    }

    /// The same program compiled twice reuses the installed code, so tests and tables that
    /// forget cannot fill the arena.
    @Test func identicalTracesShareTheirCode() {
        let program = (0..<10).map { Asm.addui($0 + 1, 2, 3) } + [Asm.br(-11), Asm.nop]
        var (cpu, bus) = machine(program)
        _ = cpu.instruction(at: 0x1000, memory: &bus)
        _ = cpu.instruction(at: 0x1008, memory: &bus)
        let line = Fetcher.cachedLine(&cpu, at: 0x1000)!
        let first = TraceCompiler.compile(&cpu, at: 0x1000, first: line, mutation: nil)!
        let second = TraceCompiler.compile(&cpu, at: 0x1000, first: line, mutation: nil)!
        #expect(unsafeBitCast(first.entry, to: UnsafeRawPointer.self) == unsafeBitCast(second.entry, to: UnsafeRawPointer.self))
        let other = TraceCompiler.compile(&cpu, at: 0x1000, first: line, mutation: .adduCarryIgnored)!
        #expect(unsafeBitCast(first.entry, to: UnsafeRawPointer.self) != unsafeBitCast(other.entry, to: UnsafeRawPointer.self))
    }

    /// Every FP-escape form (random words with D clear) between integer words, FTE on or off and
    /// any rounding mode: traces that run them through the callback against the interpreter.
    @Test(arguments: [false, true]) func anyFPEscapeRunsInTraces(trapsOn: Bool) {
        var random = Random(state: trapsOn ? 0xE5C_0001 : 0xE5C_0002)
        let table = TraceTable.make()
        for _ in 0..<300 {
            var code: [UInt32] = []
            for _ in 0..<20 {
                code.append(random.chance(55) ? 0x12 << 26 | random.next() & 0x03FF_FDFF : Self.integerWord(&random))
            }
            code += [Asm.br(-code.count - 1), Asm.nop]
            var (reference, bus) = machine(code)
            for index in 2..<32 { reference[f: index] = Self.floatBits(&random) }
            reference[.fsr] = (trapsOn ? 0x20 : 0) | random.next() & 0xC
            bus.load([Asm.ldc(.fir, 30), Asm.addui(4, 30, 30), Asm.bri(30), Asm.nop], at: 0xFFFF_FF00)
            var (traced, tracedBus) = (reference, bus)
            traced.traceTable = table.handle
            for count in [37, 1, 150, 9, 300] {
                reference.run(memory: &bus, instructions: count)
                traced.run(memory: &tracedBus, instructions: count)
                #expect(Self.difference(traced, reference) == nil, "\(code.map { String($0, radix: 16) })")
            }
        }
        #expect(table.runs > 1_000)
    }

    /// The XP: memory, FP (all by callback) and integer words in traces, with bus and parity
    /// errors reported on a chosen poll, against the interpreter.
    @Test(arguments: [UInt64(0x11_0001), 0x11_0002, 0x11_0003])
    func xpTracesMatchTheInterpreter(seed: UInt64) {
        let outcome = Self.onLargeStack { Self.memoryOutcome(seed: seed, programs: 200, mutation: nil, fpShare: 30, model: .n11) }
        #expect(outcome.mismatch == nil, "\(outcome.mismatch ?? "")")
        #expect(outcome.traces > 1_000)
    }

    @Test func xpBusFaultsAreTakenInTraces() {
        let outcome = Self.onLargeStack { Self.memoryOutcome(seed: 0x11_0001, programs: 200, mutation: .busFaultNotTaken, fpShare: 30, model: .n11) }
        #expect(outcome.mismatch != nil, "busFaultNotTaken went unnoticed")
    }
    /// The paying rule `compilesTraces` uses: traces that are mostly round trips are refused
    /// (and marked so the run loop stops asking), and runs still match the interpreter.
    @Test func thePayingRuleRefusesRoundTripTracesAndStaysExact() {
        var random = Random(state: 0x9A7_0001)
        let table = TraceTable.make(payingOnly: true)
        for _ in 0..<150 {
            let code = Self.memoryProgram(&random, fpShare: 20)
            let twins = Twins(code, &random, table: table)
            for call in 0..<20 {
                let found = twins.run(1 + random.below(300), pin: random.chance(3), checkMemory: call == 19)
                #expect(found == nil, "\(found ?? "") in \(code.map { String($0, radix: 16) })")
            }
        }
        // A load and one native word per pass: refused at the load's line, which is marked; the
        // br and its slot alone (no services) still make a trace.
        let program = Asm.li(0x2000, 2) + [Asm.ldl(0, 2, 6), Asm.addui(1, 6, 6), Asm.br(-3), Asm.nop]
        var (cpu, bus) = machine(program)
        let lone = TraceTable.make(payingOnly: true)
        cpu.traceTable = lone.handle
        cpu.run(memory: &bus, instructions: 200)
        #expect(lone.size.refused > 0)
        #expect(Fetcher.cachedLine(&cpu, at: 0x1008)!.lane & 0x40 != 0)
    }
}

private extension Array {
    var pair: (Element, Element) { (self[0], self[1]) }
}
