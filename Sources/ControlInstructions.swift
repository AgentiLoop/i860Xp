// Ld.c / st.c: control-register reads with the fir capture rule, and writes with
// user-mode protection, ITI, the fsr U-bit status restore and the epsr read-only field.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix A (ld.c, st.c); Chapter 3 (psr, epsr, dirbase, fir, fsr); section 4.2.4.6 (user-level
//   st.c); section 5.12 and Table 5-1 (user-mode write protection).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  ld.c "idest <- csrc2"; st.c "csrc2 <- isrc1ni".
//   §5.12, Table 5-1 (Table 7-1 in 1991)  user-mode st.c to dirbase, db and epsr is ignored, fir
//             is never writable, and only psr BR, BW, PIM, IM, PU, U, IT, IN, IAT, DAT, FT, DS, DIM
//             and KNF are protected (Consts.psrSupervisorOnly).
//   epsr footnote  type, stepping and cache size cannot be changed at any level (epsrFixed).
//   page 3-6  ITI in a value stored to dirbase flushes the I-cache and TLB and does not stay set.
//   page 3-7  CS8 is set by hardware at RESET; software may clear it but not set it.
//   §7.2.2    the first ld.c fir after a trap returns the trapped address (captureFaultAddress).
//   §7.9.4    st.c fsr with U set loads result status into the first adder/multiplier stage;
//             U itself always reads back as zero (writeStatus).
// N11 rules, by section of data book 240874-001:
//   §2.2.10-2.2.12  bear, ccr, p0-p3 and the four-bit selector (N11-model.md).
//   §2.2.10   ld.c bear re-arms bus and parity error traps (bearRead).
//   §2.2.6    dirbase LB: "the LB bit cannot be cleared except by resetting the processor", so
//             st.c keeps it once set. DPS is stored; it only shapes the NENE# pin.

@usableFromInline enum ControlRegisterOps {
    /// XP control-register selector: bits 24..21; 12...15 name nothing.
    @inlinable @inline(__always) static func selector(_ cpu: inout i860Xp, _ opword: UInt32) -> i860Xp.ControlRegister? {
        i860Xp.ControlRegister(rawValue: Int((opword >> 21) & 15))
    }

    // MARK: ld.c

    @inlinable static func loadControl(_ cpu: inout i860Xp, _ opword: UInt32) {
        let target = InstructionWord(opword).destination
        guard let which = selector(&cpu, opword) else { return cpu.setR(target, 0) }
        if which == .fir { return cpu.setR(target, readFaultAddress(&cpu)) }
        if which == .bear { cpu.bearRead = true }   // N11 §2.2.10: reading bear unfreezes it
        cpu.setR(target, cpu.c[which])
    }

    /// 240875-001 §7.12: the first read after a trap gives the trapped address and lets fir take
    /// the next trap's. Any other gives the address of the ld.c, or in dual-instruction mode of
    /// its floating-point companion.
    @inlinable static func readFaultAddress(_ cpu: inout i860Xp) -> UInt32 {
        guard cpu.firUnread else { return cpu.mode.dual ? cpu.pc &- 4 : cpu.pc }
        cpu.firUnread = false
        return cpu.c[.fir]
    }

    // MARK: st.c

    /// Bits that keep their old value: `kept` from the register, the rest from the source.
    @inlinable @inline(__always) static func blend(_ incoming: UInt32, over old: UInt32, keeping kept: UInt32) -> UInt32 {
        (incoming & ~kept) | (old & kept)
    }

    @inlinable static func storeControl(_ cpu: inout i860Xp, _ opword: UInt32) {
        guard let which = selector(&cpu, opword) else { return }
        let value = cpu.r[InstructionWord(opword).source1]
        let supervisor = !cpu.c.psr(Consts.psrU)

        switch which {
        case .fir:
            break
        case .psr:
            cpu.c[.psr] = supervisor ? value
                : blend(value, over: cpu.c[.psr], keeping: Consts.psrSupervisorOnly)
        case .dirbase where supervisor:
            if value & Consts.dirbaseITI != 0 {
                cpu.flushFetchCache()
                cpu.emptyPageCache()
                DataCacheUnit.resetReplacement(&cpu)
            }
            let held = cpu.c[.dirbase] & Consts.dirbaseLB
            // CS8 can be cleared by software but never set: it stays only if it was already set.
            let codeSize = cpu.c[.dirbase] & value & Consts.dirbaseCS8
            cpu.c[.dirbase] = value & ~(Consts.dirbaseITI | Consts.dirbaseCS8) | codeSize | held
        case .db where supervisor:
            cpu.c[.db] = value
        case .fsr:
            writeStatus(&cpu, value)
        case .epsr where supervisor:
            cpu.c[.epsr] = blend(value, over: cpu.c[.epsr], keeping: Consts.epsrFixedN11)
        case .ccr where supervisor, .p0 where supervisor, .p1 where supervisor,
             .p2 where supervisor, .p3 where supervisor:
            cpu[which] = value
        default: // bear is read-only
            break // privileged register written from user mode: silently ignored
        }
    }

    /// fsr is writable in both modes. With U set, the result-status fields are planted in the
    /// first adder and multiplier stages so they surface as those results retire.
    @inlinable static func writeStatus(_ cpu: inout i860Xp, _ value: UInt32) {
        let updateBit: UInt32 = 1 << 4
        if value & updateBit != 0 {
            cpu.adder.entry.reloadedFlags = value & 0x01C1_E000
            cpu.multiplier.entry.reloadedFlags = value & 0x0000_1E00
        }
        let writable = Consts.fsrWritable
        cpu.c[.fsr] = blend(value, over: cpu.c[.fsr], keeping: ~writable) & ~updateBit
    }
}
