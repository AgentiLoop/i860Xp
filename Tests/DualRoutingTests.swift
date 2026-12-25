import Testing
@testable import i860Xp

struct DualRoutingTests {
    // Intel 240329-003, Table 6-2 (6-17), transcribed independently by row.
    private static let adderRoutes = [
        "KR S2 S1 M", "KR S2 T M", "KR S2 S1 A", "KR S2 T A",
        "KI S2 S1 M", "KI S2 T M", "KI S2 S1 A", "KI S2 T A",
        "KR A S1 S2", "S1 S2 A M", "KR A S1 S2", "S1 S2 T A",
        "KI A S1 S2", "S1 S2 T M", "KI A S1 S2", "S1 S2 T A"
    ]
    private static let multiplierRoutes = [
        "KR S2 S1 M", "KR S2 T M", "KR S2 S1 M", "KR S2 T M",
        "KI S2 S1 M", "KI S2 T M", "KI S2 S1 M", "KI S2 T M",
        "KR M S1 S2", "S1 S2 M M", "KR M S1 S2", "S1 S2 T M",
        "KI M S1 S2", "S1 S2 T M", "KI M S1 S2"
    ]

    @Test(arguments: 0..<16, [Asm.ss, Asm.sd, Asm.dd])
    func routesAndLoads(route: Int, precision: UInt32) {
        for fromAdder in [false, true] {
            // Table 6-2 reserves PFMAM/PFMSM code 15.
            if !fromAdder && route == 15 { continue }
            for subtract in [false, true] {
                for destination in [0, 2, 4, 6] {
                    let names = (fromAdder ? Self.adderRoutes : Self.multiplierRoutes)[route].split(separator: " ")
                    // Section 6.5 forbids src1 == dest when src1 feeds M-op1 or K.
                    if destination == 2 && (names[0] == "S1" || [1, 3, 5, 7].contains(route)) { continue }
                    var cpu = i860Xp()
                    cpu.reset(interruptPin: false)
                    let sourceDouble = precision == Asm.dd
                    let resultDouble = precision != Asm.ss
                    func bits(_ value: Double, wide: Bool) -> UInt64 {
                        wide ? value.bitPattern : UInt64(Float(value).bitPattern)
                    }
                    // Independent field packing from §6.5, not the production helper.
                    func packed(_ raw: UInt64, wide: Bool) -> UInt64 {
                        if wide { return raw }
                        let sign = (raw >> 31) & 1
                        let exponent = (raw >> 23) & 255
                        let fraction = raw & 0x7FFFFF
                        return sign << 63 | exponent << 52 | fraction << 29
                    }
                    func unpacked(_ raw: UInt64, wide: Bool) -> UInt64 {
                        if wide { return raw }
                        return (raw >> 63) << 31 | ((raw >> 52) & 255) << 23 | ((raw >> 29) & 0x7FFFFF)
                    }
                    // Distinct values make every input path observable. Mixed .sd
                    // reads the same register bits at different precisions.
                    cpu.setFPair(2, sourceDouble ? Double(2).bitPattern : UInt64(Float(2).bitPattern) | UInt64(0x4008_0000) << 32)
                    cpu.setFPair(4, sourceDouble ? Double(3).bitPattern : UInt64(Float(3).bitPattern) | UInt64(0x4014_0000) << 32)
                    cpu.kr = packed(bits(5, wide: sourceDouble), wide: sourceDouble)
                    cpu.ki = packed(bits(7, wide: sourceDouble), wide: sourceDouble)
                    cpu.t = packed(bits(11, wide: resultDouble), wide: resultDouble)
                    cpu.multiplier.middle = i860Xp.makeLatch(resultDouble, 13, 13)
                    cpu.multiplier.exit = cpu.multiplier.middle
                    cpu.adder.exit = i860Xp.makeLatch(resultDouble, 17, 17)
                    var before = cpu
                    let output = fromAdder ? before.adder.exit : before.multiplier.exit
                    func value(_ name: Substring, wide: Bool, forwarding: Bool) -> Double {
                        let raw: UInt64
                        switch name {
                        case "S1", "S2":
                            let register = name == "S1" ? 2 : 4
                            if forwarding && destination != 0 && register == destination {
                                raw = wide ? output.value : UInt64(output.single)
                            } else { raw = before.fPair(register) }
                        case "KR": raw = unpacked(before.kr, wide: wide)
                        case "KI": raw = unpacked(before.ki, wide: wide)
                        case "T": raw = unpacked(before.t, wide: wide)
                        case "A": raw = before.adder.exit.value
                        default: raw = before.multiplier.exit.value
                        }
                        return wide ? Double(bitPattern: raw) : Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
                    }
                    let product = value(names[0], wide: sourceDouble, forwarding: false)
                        * value(names[1], wide: sourceDouble, forwarding: true)
                    let left = value(names[2], wide: resultDouble, forwarding: true)
                    let right = value(names[3], wide: resultDouble, forwarding: true)
                    let sum = subtract ? left - right : left + right
                    let instruction = Asm.fp(UInt32(route) | (subtract ? 0x10 : 0), 2, 4, destination,
                                             precision | (fromAdder ? Asm.piped : 0))
                    cpu.dualOperation(instruction)
                    #expect(cpu.multiplier.entry.value == bits(product, wide: resultDouble))
                    #expect(cpu.adder.entry.value == bits(sum, wide: resultDouble))
                    #expect(cpu.multiplier.entry.double == resultDouble && cpu.adder.entry.double == resultDouble)
                    if destination != 0 {
                        #expect(cpu[f: destination] == UInt32(truncatingIfNeeded: output.value))
                        if output.double { #expect(cpu.fPair(destination) == output.value) }
                    }
                    let loadsT = [2, 3, 6, 7, 8, 11, 12].contains(route)
                    #expect(cpu.t == (loadsT ? packed(before.multiplier.exit.value, wide: before.multiplier.exit.double) : before.t))
                    let loadedK = packed(sourceDouble ? before.fPair(2) : UInt64(before[f: 2]), wide: sourceDouble)
                    #expect(cpu.kr == ([1, 3].contains(route) ? loadedK : before.kr))
                    #expect(cpu.ki == ([5, 7].contains(route) ? loadedK : before.ki))
                    #expect(cpu[f: 0] == 0 && cpu[f: 1] == 0)
                    #expect(!cpu.trapQueued)
                }
            }
        }
    }
}
