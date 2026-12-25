// Opt-in kernel benchmarks: `i860Xp_BENCH=1 swift test -c release --filter ZZBench` prints MIPS,
// best of 5, for each loop. i860Xp_MODEL=xp runs the N11 (default xr, the N10), i860Xp_ONLY=<name>
// one kernel, i860Xp_TOTAL the instructions per run (default 200 million).
import Foundation
import Testing
@testable import i860Xp

final class FastRAM: @unchecked Sendable {
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 22)
    init() { bytes.initialize(repeating: 0, count: 1 << 22) }
}

struct FastBus: i860XpBus {
    let ram: FastRAM
    @inline(__always) func p(_ a: UInt32) -> UnsafeMutablePointer<UInt8> { ram.bytes + Int(a & 0x3F_FFFF) }
    mutating func readByte(at a: UInt32) -> UInt8 { p(a).pointee }
    mutating func readWord(at a: UInt32) -> UInt16 { UInt16(bigEndian: UnsafeRawPointer(p(a & ~1)).loadUnaligned(as: UInt16.self)) }
    mutating func longRead(at a: UInt32) -> UInt32 { UInt32(bigEndian: UnsafeRawPointer(p(a & ~3)).loadUnaligned(as: UInt32.self)) }
    mutating func writeByte(_ v: UInt8, at a: UInt32) { p(a).pointee = v }
    mutating func writeWord(_ v: UInt16, at a: UInt32) { UnsafeMutableRawPointer(p(a & ~1)).storeBytes(of: v.bigEndian, as: UInt16.self) }
    mutating func writeLong(_ v: UInt32, at a: UInt32) { UnsafeMutableRawPointer(p(a & ~3)).storeBytes(of: v.bigEndian, as: UInt32.self) }
    mutating func readBootByte(at a: UInt32) -> UInt8 { 0 }
    mutating func load(_ program: [UInt32], at address: UInt32) {
        for (i, w) in program.enumerated() { writeLong(w, at: (address &+ UInt32(i) * 4) ^ 4) }
    }
}

@Suite struct ZZBenchTests {
    func bench(_ name: String, _ program: [UInt32], setup: (inout i860Xp, inout FastBus) -> Void = { _, _ in }) {
        if let only = ProcessInfo.processInfo.environment["i860Xp_ONLY"], only != name { return }
        var best = 0.0
        var pc: UInt32 = 0, r4: UInt32 = 0, runs = 0
        for _ in 0..<5 {
            var cpu = i860Xp()
            cpu.reset(model: ProcessInfo.processInfo.environment["i860Xp_MODEL"] == "xp" ? .n11 : .n10)
            cpu[.dirbase] = 0
            cpu.pc = 0x1000
            for i in 1..<32 { cpu[r: i] = 0 }
            var bus = FastBus(ram: FastRAM())
            bus.load(program, at: 0x1000)
            cpu[r: 5] = 0xFFFF_FFFF
            cpu[r: 6] = 0x8000
            setup(&cpu, &bus)
            let total = Int(ProcessInfo.processInfo.environment["i860Xp_TOTAL"] ?? "200000000")!
            let start = ContinuousClock.now
            var done = 0
            while done < total { done += cpu.run(memory: &bus, instructions: 6250) }
            let d = start.duration(to: .now)
            let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
            best = max(best, Double(done) / s / 1e6)
            (pc, r4, runs) = (cpu.pc, cpu[r: 4], cpu.traceTable == 0 ? -1 : TraceTable.at(cpu.traceTable).runs)
        }
        print(String(format: "BENCH %@ %-10@ %6.1f MIPS best of 5, pc %08X r4 %u traces %d", ProcessInfo.processInfo.environment["i860Xp_MODEL"] ?? "xr", name, best, pc, r4, runs))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_BENCH"] != nil))
    func all() {
        // L: addu 1,r4,r4; xor r0..; btne r4,r5,L
        bench("integer", [Asm.addui(1, 4, 4), Asm.rrr(0x3C, 4, 4, 7), Asm.adds(4, 7, 8), Asm.btne(4, 5, -4)])
        // ld.l 0(r6),r7; addu 1,r7,r7; st.l r7,0(r6); addu 1,r4,r4; btne
        bench("loadstore", [Asm.ldl(0, 6, 7), Asm.addui(1, 7, 7), Asm.stl(7, 0, 6), Asm.addui(1, 4, 4), Asm.btne(4, 5, -5)])
        // pfadd.ss f2,f4,f4; pfmul.ss f2,f5,f5; addu; btne
        bench("fp-pipe", [Asm.fp(0x30, 2, 4, 4, Asm.piped), Asm.fp(0x20, 2, 5, 5, Asm.piped), Asm.addui(1, 4, 4), Asm.btne(4, 5, -4)])
        // br with delay slot: L: addu; br L; addu (delay)
        bench("br-delay", [Asm.addui(1, 4, 4), Asm.br(-2), Asm.addui(1, 9, 9), Asm.nop])
        // fld.d / fst.d loop
        bench("fld-fst", [Asm.fld(0, 6, 8, size: 8), Asm.fst(8, 8, 6, size: 8), Asm.addui(1, 4, 4), Asm.btne(4, 5, -4)])
        // dual mode: d.fnop entry then pairs (d.pfadd ; addu)
        bench("dual", [Asm.fp(0x30, 2, 4, 4, Asm.piped | Asm.dual), Asm.nop,
                       Asm.fp(0x30, 2, 4, 4, Asm.piped | Asm.dual), Asm.addui(1, 4, 4),
                       Asm.fp(0x30, 2, 5, 5, Asm.piped | Asm.dual), Asm.btne(4, 5, -4)])
        // paging on: identity map 4MB with one directory + one page table
        bench("paged-ls", [Asm.ldl(0, 6, 7), Asm.addui(1, 7, 7), Asm.stl(7, 0, 6), Asm.addui(1, 4, 4), Asm.btne(4, 5, -5)]) { cpu, bus in
            let dir: UInt32 = 0x20_0000, table: UInt32 = 0x20_1000
            bus.writeLong(table | 0x67, at: dir ^ 4)
            for page in 0..<1024 as Range<UInt32> { bus.writeLong(page << 12 | 0x67, at: (table + page * 4) ^ 4) }
            cpu[.dirbase] = dir | 1
        }
    }
}
