import Testing
@testable import i860Xp

/// The mode schedule against Figure 6-11 and the DIM and DS definitions (240329-003 page 3-4).
struct ExecutionStateTests {
    /// D bits of successive units, and the modes they are executed in.
    @Test(arguments: [
        ([true, true, false, false, false], [false, true, true, true, false]),   // Figure 6-11 (1 of 2)
        ([true, false, false], [false, true, false]),                            // (2 of 2): one pair
        ([true, true, false, true, false, false, false], [false, true, true, true, true, true, false]),
    ])
    func modesFollowTheFigure(dBits: [Bool], modes: [Bool]) {
        var mode = ModeSchedule()
        for (d, dual) in zip(dBits, modes) {
            #expect(mode.dual == dual)
            if d { mode.pairsOwed = mode.dual ? 2 : 1 }
            mode.advance(to: 0x1000)
        }
    }

    @Test func modesChangeOnlyOnPairBoundaries() {
        var mode = ModeSchedule(pairsOwed: 1)
        mode.advance(to: 0x1004)
        #expect(mode == ModeSchedule(pairsOwed: 1) && mode.switchesNext && !mode.isDual(at: 0x1004))
        #expect(mode.isDual(at: 0x1008))
        mode.advance(to: 0x1008)
        #expect(mode == ModeSchedule(dual: true) && mode.switchesNext)
    }

    /// What a trap saves in DIM and DS is enough to carry on.
    @Test(arguments: [ModeSchedule(), ModeSchedule(pairsOwed: 1), ModeSchedule(dual: true), ModeSchedule(dual: true, pairsOwed: 1)])
    func savedBitsRestoreTheSchedule(mode: ModeSchedule) {
        #expect(ModeSchedule(savedDual: mode.dual, savedSwitch: mode.switchesNext) == mode)
    }
}
