import Testing
@testable import i860Xp

/// The manual's own programs, run.
///
/// Every other test here was written from a sentence of the manual and checks one
/// rule. These are the examples Intel printed for programmers to copy, executed
/// instruction for instruction: if a rule has been read correctly on its own but the
/// instructions do not add up to the thing the example is for, this is what notices.
@Suite struct ManualProgramTests {

    /// Example 8-1, the recommended way to read a misaligned 32-bit value whose
    /// address is in r8:
    ///
    ///     andnot 3, r8, r9      // Get address aligned on 4-byte boundary
    ///     ld.l   0(r9), r10     // Get low 32-bit value
    ///     ld.l   4(r9), r11     // Get high 32-bit value
    ///     and    3, r8, r9      // Get byte offset
    ///     shl    3, r9, r9      // Convert to bit offset
    ///     shr    r9, r0, r0     // Set shift count
    ///     shrd   r11, r10, r9   // Put 32-bit value into r9
    ///
    /// Seven instructions that between them exercise the two logical forms, two
    /// loads, two shifts, the SC field that `shr` writes and `shrd` reads, and the
    /// little-endian order of memory. If any of those is wrong, the answer is wrong.
    @Test(arguments: 0...3) func exampleEightOneReadsAMisalignedLong(offset: Int) {
        let program = [
            Asm.imm(0x35, 3, 8, 9),             // andnot 3, r8, r9
            Asm.ldl(0, 9, 10),                  // ld.l 0(r9), r10
            Asm.ldl(4, 9, 11),                  // ld.l 4(r9), r11
            Asm.imm(0x31, 3, 8, 9),             // and 3, r8, r9
            Asm.imm(0x29, 3, 9, 9),             // shl 3, r9, r9
            Asm.rrr(0x2A, 9, 0, 0),             // shr r9, r0, r0
            Asm.rrr(0x2C, 11, 10, 9),           // shrd r11, r10, r9
            Asm.nop
        ]
        var (cpu, bus) = machine(program)
        // Eight bytes of memory, least significant first, as the i860 reads them.
        let bytes: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]
        func long(_ at: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) }
        }
        bus.writeLittleLong(long(0), at: 0x40)
        bus.writeLittleLong(long(4), at: 0x44)
        cpu[r: 8] = UInt32(0x40 + offset)

        step(&cpu, &bus, program.count)
        #expect(cpu[r: 9] == long(offset),
                "the 32-bit value at 0x\(String(0x40 + offset, radix: 16))")
    }

    /// Example 8-2, the recommended subroutine entry and exit:
    ///
    ///     adds -(Locals+8), sp, sp     // allocate
    ///     st.l fp, Locals(sp)          // save the old frame pointer below the old sp
    ///     adds Locals, sp, fp          // set the new frame pointer
    ///     st.l r1, 4(fp)               // save the return address
    ///     st.l r5, -4(fp)              // save a local register
    ///     …
    ///     ld.l -4(fp), r5              // restore it
    ///     mov  fp, sp                  // deallocate
    ///     ld.l 4(fp), r1               // restore the return address
    ///     ld.l 0(fp), fp               // restore the old frame pointer
    ///     bri  r1                      // return
    ///     adds 8, sp, sp               // the delay slot deallocates the save area
    ///
    /// The whole of it has to agree with itself: the frame the entry code builds is
    /// the frame the exit code takes apart, and sp, fp and r1 must come back exactly
    /// as they were.
    @Test func exampleEightTwoBuildsAndUnwindsAFrame() {
        let locals = 24                              // Locals + 8 is a multiple of 16
        let program = [
            // entry
            Asm.addsi(-(locals + 8), 2, 2),          // adds -(Locals+8), sp, sp
            Asm.stl(3, locals, 2),                   // st.l fp, Locals(sp)
            Asm.addsi(locals, 2, 3),                 // adds Locals, sp, fp
            Asm.stl(1, 4, 3),                        // st.l r1, 4(fp)
            Asm.stl(5, -4, 3),                       // st.l r5, -4(fp)
            // the body does something to the local register
            Asm.addui(0x1234, 0, 5),
            // exit
            Asm.ldl(-4, 3, 5),                       // ld.l -4(fp), r5
            Asm.rrr(0x28, 0, 3, 2),                  // mov fp, sp  =  shl r0, fp, sp
            Asm.ldl(4, 3, 1),                        // ld.l 4(fp), r1
            Asm.ldl(0, 3, 3),                        // ld.l 0(fp), fp
            Asm.bri(1),                              // bri r1
            Asm.addui(8, 2, 2),                      // adds 8, sp, sp  (the delay slot)
            Asm.nop, Asm.nop
        ]
        var (cpu, bus) = machine(program)
        cpu[r: 1] = 0x2000                           // the return address
        cpu[r: 2] = 0x8000                           // sp
        cpu[r: 3] = 0x7000                           // fp
        cpu[r: 5] = 0xFEED_FACE                      // the local register
        // Twelve instructions: the entry, the body, the exit, the branch and its
        // delay slot. One cycle more would carry the processor past the return.
        step(&cpu, &bus, 12)

        #expect(cpu.pc == 0x2000, "it returned to r1")
        #expect(cpu[r: 2] == 0x8000, "sp is back where it started")
        #expect(cpu[r: 3] == 0x7000, "fp is the one the entry code saved at 0(fp)")
        #expect(cpu[r: 1] == 0x2000, "and the return address survived")
        #expect(cpu[r: 5] == 0xFEED_FACE, "so did the local register")
    }

    /// The same frame, examined where the manual says it is: "RETURN POINTER" above
    /// the frame pointer and "OLD FRAME POINTER" at it (Figure 8-2).
    @Test func theFrameIsLaidOutAsFigureEightTwoDraws() {
        let locals = 24
        let program = [
            Asm.addsi(-(locals + 8), 2, 2),
            Asm.stl(3, locals, 2),
            Asm.addsi(locals, 2, 3),
            Asm.stl(1, 4, 3),
            Asm.nop, Asm.nop
        ]
        var (cpu, bus) = machine(program)
        cpu[r: 1] = 0x2000
        cpu[r: 2] = 0x8000
        cpu[r: 3] = 0x7000
        step(&cpu, &bus, 4)
        let fp = cpu[r: 3]
        #expect(fp == 0x8000 - 8, "the frame pointer sits Locals above the new sp")
        #expect(bus.readLittleLong(at: fp) == 0x7000, "the old frame pointer is at 0(fp)")
        #expect(bus.readLittleLong(at: fp &+ 4) == 0x2000, "the return pointer is at 4(fp)")
    }
}

