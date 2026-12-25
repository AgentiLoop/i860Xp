import Foundation
import Testing
@testable import i860Xp

/// Opt-in: `i860Xp_BENCH=1 swift test -c release --filter benchmark` prints the rate of a
/// loop of loads, stores, arithmetic and a delayed branch.
@Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
func benchmark() {
    let program = Asm.li(0x2000, 2) + [
        Asm.addsi(-1, 0, 5), Asm.orh(0x0100, 0, 4),   // 16 million iterations
        Asm.bla(5, 4, 1), Asm.nop,
        // loop:
        Asm.ldl(0, 2, 6), Asm.addui(3, 6, 6), Asm.stl(6, 0, 2), Asm.imm(0x29, 1, 6, 7),
        Asm.rrr(0x3C, 6, 7, 8), Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.bla(5, 4, -7), Asm.addui(1, 9, 9),
        Asm.br(-1), Asm.nop,
    ]
    var (cpu, bus) = machine(program, bigEndian: true)
    cpu[.fsr] = 0
    let start = Date()
    let count = cpu.run(memory: &bus, instructions: 100_000_000)
    let seconds = Date().timeIntervalSince(start)
    print(String(format: "i860: %d instructions in %.2f s = %.1f million a second (r9 = %d)", count, seconds, Double(count) / seconds / 1e6, cpu[r: 9]))
    #expect(cpu[r: 9] > 1_000_000)
}

/// Opt-in: `i860Xp_BENCH=1 swift test -c release --filter traceBenchmark` prints each kernel's
/// rate through the interpreter and through native traces, and checks they end in the same state.
@Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
func traceBenchmark() {
    let loop = Asm.li(0x2000, 2) + [Asm.addsi(-1, 0, 5), Asm.orh(0x0100, 0, 4), Asm.bla(5, 4, 1), Asm.nop]
    let kernels: [(String, [UInt32])] = [
        ("integer", loop + [
            Asm.addui(3, 6, 6), Asm.imm(0x29, 1, 6, 7), Asm.rrr(0x3C, 6, 7, 8), Asm.adds(6, 8, 10),
            Asm.subu(10, 7, 11), Asm.imm(0x2B, 2, 11, 12), Asm.bla(5, 4, -7), Asm.addui(1, 9, 9),
            Asm.br(-1), Asm.nop]),
        ("load/store", loop + [
            Asm.ldl(0, 2, 6), Asm.addui(3, 6, 6), Asm.stl(6, 0, 2), Asm.imm(0x29, 1, 6, 7),
            Asm.rrr(0x3C, 6, 7, 8), Asm.fp(0x30, 2, 3, 4, Asm.ss), Asm.bla(5, 4, -7), Asm.addui(1, 9, 9),
            Asm.br(-1), Asm.nop]),
        ("pfadd/pfmul", loop + [
            Asm.fp(0x30, 2, 4, 6, Asm.piped), Asm.fp(0x20, 6, 8, 10, Asm.piped),
            Asm.fp(0x30, 10, 12, 14, Asm.piped), Asm.fp(0x20, 14, 2, 16, Asm.piped),
            Asm.fp(0x30, 16, 4, 18, Asm.piped), Asm.fp(0x20, 18, 8, 20, Asm.piped),
            Asm.bla(5, 4, -7), Asm.addui(1, 9, 9), Asm.br(-1), Asm.nop]),
        ("pfadd.dd/pfmul.dd", loop + [
            Asm.fp(0x30, 2, 4, 6, Asm.piped | Asm.dd), Asm.fp(0x20, 6, 8, 10, Asm.piped | Asm.dd),
            Asm.fp(0x30, 10, 12, 14, Asm.piped | Asm.dd), Asm.fp(0x20, 14, 2, 16, Asm.piped | Asm.dd),
            Asm.fp(0x30, 16, 4, 18, Asm.piped | Asm.dd), Asm.fp(0x20, 18, 8, 20, Asm.piped | Asm.dd),
            Asm.bla(5, 4, -7), Asm.addui(1, 9, 9), Asm.br(-1), Asm.nop]),
        ("fld/pfadd/fst", loop + [
            Asm.fld(0, 2, 6, size: 4), Asm.fp(0x30, 6, 4, 8, Asm.piped), Asm.fst(8, 4, 2, size: 4),
            Asm.fld(8, 2, 10, size: 8), Asm.fp(0x20, 10, 2, 12, Asm.piped | Asm.sd), Asm.addui(1, 9, 9),
            Asm.bla(5, 4, -7), Asm.nop, Asm.br(-1), Asm.nop]),
        ("scalar fadd/fix", loop + [
            Asm.fp(0x30, 2, 4, 6, 0), Asm.fp(0x32, 6, 0, 8, 0), Asm.fp(0x20, 4, 2, 10, 0),
            Asm.fp(0x33, 10, 0, 12, 0), Asm.addui(1, 9, 9), Asm.nop,
            Asm.bla(5, 4, -7), Asm.nop, Asm.br(-1), Asm.nop]),
        ("dual mode", loop + [
            Asm.fp(0x30, 2, 4, 6, Asm.piped | Asm.dual), Asm.addui(1, 9, 9),
            Asm.fp(0x20, 6, 8, 10, Asm.piped | Asm.dual), Asm.addui(3, 6, 7),
            Asm.fp(0x30, 10, 4, 12, Asm.piped | Asm.dual), Asm.adds(7, 9, 11),
            Asm.fp(0x30, 12, 4, 14, Asm.piped), Asm.bla(5, 4, -7), Asm.addui(0, 0, 0),
            Asm.br(-1), Asm.nop]),
    ]
    let count = 15_000_000
    for (name, program) in kernels {
        // Best of three, alternating, so load from other processes hits both sides alike.
        var rates: [Double] = [0, 0]
        var ends: [i860Xp] = []
        for round in 0..<6 {
            let traced = round % 2 == 1
            var (cpu, bus) = machine(program, bigEndian: true)
            cpu[.fsr] = 0
            for index in 2..<32 { cpu[f: index] = Float(index).bitPattern / 2 + 0x1F00_0000 }
            if traced { cpu.traceTable = TraceTable.make(payingOnly: true).handle }
            let start = Date()
            let done = cpu.run(memory: &bus, instructions: count)
            rates[traced ? 1 : 0] = max(rates[traced ? 1 : 0], Double(done) / Date().timeIntervalSince(start) / 1e6)
            if round < 2 { ends.append(cpu) }
        }
        let runs = TraceTable.at(ends[1].traceTable).runs
        print(String(format: "%-18@ interpreter %6.1f  traces %6.1f  million/s  (x%.2f, %d trace runs)",
                     name as NSString, rates[0], rates[1], rates[1] / rates[0], runs))
        #expect(ends[0].hasSameState(as: ends[1]) && ends[0].executed == ends[1].executed, "\(name)")
    }
}

/// Opt-in: `i860Xp_BENCH=1 swift test -c release --filter traceBreakEven` measures where traces
/// with round trips start to pay: one load (a word and a poll served by the interpreter) and k
/// native words per pass, with every trace compiled. TraceTable.entryCost and serviceCost come from this.
@Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
func traceBreakEven() {
    for k in [1, 2, 3, 4, 6, 8, 12, 16] {
        let loop = Asm.li(0x2000, 2) + [Asm.addsi(-1, 0, 5), Asm.orh(0x0100, 0, 4), Asm.bla(5, 4, 1), Asm.nop]
        var body = [Asm.ldl(0, 2, 6)] + (0..<k).map { Asm.addui($0 + 1, 6, 7 + $0 % 4) }
        if body.count % 2 == 1 { body.append(Asm.addui(1, 9, 9)) }
        let program = loop + body + [Asm.bla(5, 4, -(body.count + 1)), Asm.nop, Asm.br(-1), Asm.nop]
        var rates = [0.0, 0.0]
        for round in 0..<6 {
            var (cpu, bus) = machine(program, bigEndian: true)
            if round % 2 == 1 { cpu.traceTable = TraceTable.make().handle }
            let start = Date()
            let done = cpu.run(memory: &bus, instructions: 10_000_000)
            rates[round % 2] = max(rates[round % 2], Double(done) / Date().timeIntervalSince(start) / 1e6)
        }
        print(String(format: "break-even: %2d native words + 1 load per pass: traces x%.2f", k + 2, rates[1] / rates[0]))
    }
}
