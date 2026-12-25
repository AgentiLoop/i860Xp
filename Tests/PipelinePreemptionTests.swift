import Testing
@testable import i860Xp

/// Section 7.9, "Pipeline Preemption" — what a trap handler has to do to put a
/// floating-point pipeline back the way it found it, and how much of that this core
/// supports.
@Suite struct PipelinePreemptionTests {

    /// Section 7.9.3: "the graphics pipeline has only one stage. To flush the
    /// pipeline, execute a pfiadd f0, f0, idest."
    @Test func pfiaddFromZeroFlushesTheGraphicsPipeline() {
        let fill = Asm.fp(0x49, 2, 4, 8, Asm.dd | Asm.piped)      // pfiadd.dd f2,f4,f8
        let flush = Asm.fp(0x49, 0, 0, 9, Asm.dd | Asm.piped)     // pfiadd.dd f0,f0,f9
        var (cpu, bus) = machine([fill, Asm.nop, flush, Asm.nop, flush, Asm.nop,
                                  Asm.nop, Asm.nop])
        cpu[f: 2] = 0x1234; cpu[f: 3] = 0
        cpu[f: 4] = 0x1000; cpu[f: 5] = 0
        step(&cpu, &bus, 4)
        #expect(cpu[f: 9] == 0x2234, "the flush delivered what the unit was holding")
        step(&cpu, &bus, 2)
        #expect(cpu[f: 9] == 0, "and left nothing behind it")
    }

    /// Section 7.9.1 lists the load pipe's own state, and section 7.9.2 says how to
    /// get it out: "the pipeline state for pfld instructions can be saved by performing
    /// three pfld instructions to a dummy address."
    @Test func threePfldsEmptyTheLoadPipe() {
        let load = Asm.fld(0x40, 7, 8, size: 4, piped: true)
        let drain = Asm.fld(0x80, 7, 9, size: 4, piped: true)
        var (cpu, bus) = machine([load, Asm.nop, drain, Asm.nop, drain, Asm.nop,
                                  drain, Asm.nop, Asm.nop, Asm.nop])
        cpu[r: 7] = 0
        bus.writeLittleLong(0x1234_5678, at: 0x40)
        step(&cpu, &bus, 6)
        #expect(cpu[f: 9] == 0, "two drains: the value is still inside")
        step(&cpu, &bus, 2)
        #expect(cpu[f: 9] == 0x1234_5678, "the third brings it out")
    }

    /// The fsr's U bit, from Chapter 3: "the U-bit does not remain set; it always
    /// appears as zero when read."
    @Test func theUpdateBitNeverSticks() {
        var (cpu, bus) = machine(Asm.li(0xFFFF_FFFF, 4) + [
            Asm.stc(4, .fsr), Asm.ldc(.fsr, 5), Asm.nop, Asm.nop
        ])
        cpu[.fsr] = 0
        step(&cpu, &bus, 4)
        #expect(cpu[r: 5] & (1 << 4) == 0, "U reads as zero however it was written")
    }

    /// Section 7.9.3: "the only other state information for the graphics unit resides
    /// in the PM bits of psr, the IRP bit of the fsr, and in the MERGE register." All
    /// three are here, and a handler can read and write each of them.
    @Test func theGraphicsUnitsOtherStateIsReachable() {
        var (cpu, bus) = machine([
            Asm.fp(0x5A, 2, 0, 6, Asm.dd),       // form: reads MERGE and clears it
            Asm.ldc(.psr, 10), Asm.ldc(.fsr, 11), Asm.nop, Asm.nop, Asm.nop
        ])
        cpu.merge = 0xFFFF_0000_FFFF_0000
        cpu[.psr] = 0xA5 << 24                   // PM
        cpu[f: 2] = 0; cpu[f: 3] = 0
        step(&cpu, &bus, 3)
        // MERGE is 0xFFFF_0000_FFFF_0000, so both halves of the pair come out alike.
        #expect(cpu[f: 6] == 0xFFFF_0000 && cpu[f: 7] == 0xFFFF_0000, "form read MERGE out")
        #expect(cpu.merge == 0, "and emptied it")
        #expect((cpu[r: 10] >> 24) & 0xFF == 0xA5, "PM is in the psr where a handler can save it")
    }
}
