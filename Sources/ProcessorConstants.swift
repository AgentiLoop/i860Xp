// Bit assignments and magic numbers: psr, epsr, dirbase and fsr fields, PTE bits,
// instruction-format bits, trap address, watchdog limit and TLB attributes.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Chapter 3 (psr, epsr, dirbase, fsr fields); Chapter 4 (PTE bits); Appendix B (format bits);
//   section 7.2 (trap vector).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Chapter 3  psr, epsr, dirbase and fsr bit positions; Figure 3-5 for fsr bits 26-29.
//   Table 5-1 footnotes  psrSupervisorOnly (bits 0, 1, 4-15) and the epsr read-only fields.
//   Chapter 4  page-table entry bits P, W, U, WT, CD, A, D.
//   §7.2      the trap vector 0xFFFFFF00.
//   §5.14     lockStepLimit: the watchdog fires after 30-33 instructions; 33 is this package's
//             choice, the end of the range that never faults a permitted sequence.
//   §6.8      d.fnop is shrd r0,r0,r0 with the D bit.
// N11 rules, by section of data book 240874-001:
//   Figures 2.5, 2.7, 2.13  epsr, fsr and page-table bits added by the N11.

@usableFromInline enum Consts {
    // MARK: machine-wide numbers

    @usableFromInline static let vectorAddress: UInt32 = 0xFFFF_FF00
    @usableFromInline static let lockStepLimit: UInt64 = 33

    // MARK: psr — bit-by-bit from bit 0 upward

    @usableFromInline static let psrBR: UInt32 = 1 << 0, psrBW: UInt32 = 1 << 1
    @usableFromInline static let psrCC: UInt32 = 1 << 2, psrLCC: UInt32 = 1 << 3
    @usableFromInline static let psrIM: UInt32 = 1 << 4, psrPIM: UInt32 = 1 << 5
    @usableFromInline static let psrU: UInt32 = 1 << 6, psrPU: UInt32 = 1 << 7
    @usableFromInline static let psrIT: UInt32 = 1 << 8, psrIN: UInt32 = 1 << 9
    @usableFromInline static let psrIAT: UInt32 = 1 << 10, psrDAT: UInt32 = 1 << 11
    @usableFromInline static let psrFT: UInt32 = 1 << 12, psrDS: UInt32 = 1 << 13
    @usableFromInline static let psrDIM: UInt32 = 1 << 14, psrKNF: UInt32 = 1 << 15

    /// Shift counter (bits 21..17), pixel size (23..22), pixel mask (31..24).
    @usableFromInline static let psrSCShift: UInt32 = 17, psrSC: UInt32 = 0x1F << 17
    @usableFromInline static let psrPSShift: UInt32 = 22, psrPS: UInt32 = 0x3 << 22
    @usableFromInline static let psrPMShift: UInt32 = 24, psrPM: UInt32 = 0xFF << 24

    /// Mask of every psr trap-cause bit (instruction, interrupt, both access faults, FP).
    @usableFromInline static let psrTrapBits: UInt32 = 0x1F << 8
    /// The low half-word bar CC and LCC: what user mode may not change.
    @usableFromInline static let psrSupervisorOnly: UInt32 = 0xFFFF & ~(0x3 << 2)

    // MARK: epsr

    @usableFromInline static let epsrIL: UInt32 = 1 << 13, epsrWP: UInt32 = 1 << 14
    @usableFromInline static let epsrInterruptBit: UInt32 = 1 << 17
    @usableFromInline static let epsrBE: UInt32 = 1 << 23, epsrOF: UInt32 = 1 << 24
    /// Type, stepping and the fields up to INT that st.c cannot touch: bits 12..0 and 21..17.
    @usableFromInline static let epsrFixed: UInt32 = 0x1F << 17 | 0x1FFF

    // MARK: dirbase

    @usableFromInline static let dirbaseATE: UInt32 = 1 << 0, dirbaseBL: UInt32 = 1 << 4
    @usableFromInline static let dirbaseITI: UInt32 = 1 << 5, dirbaseCS8: UInt32 = 1 << 7
    /// N11 only (reserved on the N10): LB 6 (data book 240874-001, Figure 2.6).
    @usableFromInline static let dirbaseLB: UInt32 = 1 << 6

    // MARK: fsr

    @usableFromInline static let fsrFZ: UInt32 = 1 << 0, fsrTI: UInt32 = 1 << 1
    @usableFromInline static let fsrFTE: UInt32 = 1 << 5, fsrSE: UInt32 = 1 << 8
    /// Multiplier status 11..9, adder status 15..13.
    @usableFromInline static let fsrMU: UInt32 = 1 << 9, fsrMO: UInt32 = 1 << 10, fsrMI: UInt32 = 1 << 11
    @usableFromInline static let fsrAU: UInt32 = 1 << 13, fsrAO: UInt32 = 1 << 14, fsrAI: UInt32 = 1 << 15
    /// Result register, bits 21..17.
    @usableFromInline static let fsrRRShift: UInt32 = 17, fsrRR: UInt32 = 0x1F << 17
    /// Result-precision flags: load, integer, multiplier, adder (bits 26..29).
    @usableFromInline static let fsrLRP: UInt32 = 1 << 26, fsrIRP: UInt32 = 1 << 27
    @usableFromInline static let fsrMRP: UInt32 = 1 << 28, fsrARP: UInt32 = 1 << 29
    /// What st.c writes directly: RR and the low nine bits, less U, which always reads as zero.
    @usableFromInline static let fsrWritable: UInt32 = 0x1F << 17 | 0xF << 5 | 0xF

    // MARK: page-table entries

    @usableFromInline static let pagePresent: UInt32 = 1 << 0, pageWritable: UInt32 = 1 << 1, pageUser: UInt32 = 1 << 2
    @usableFromInline static let pageWriteThrough: UInt32 = 1 << 3, pageCacheDisable: UInt32 = 1 << 4
    @usableFromInline static let pageAccessed: UInt32 = 1 << 5, pageDirty: UInt32 = 1 << 6
    /// What the TLB keeps of an entry besides its frame (Figures 3.1 and 3.2 of 240874-001).
    @usableFromInline static let pageAttributes: UInt32 = pagePresent | pageWritable | pageUser | pageWriteThrough | pageCacheDisable | pageDirty

    // MARK: instruction words

    /// Top six bits; 0x12 there is the FP escape.
    @usableFromInline static let opcodeMask: UInt32 = 0x3F << 26
    @usableFromInline static let opcodeFP: UInt32 = 0x12 << 26
    @usableFromInline static let opcodeTrap: UInt32 = 0x11 << 26
    /// Bit 26 selects the immediate form of a REG-format instruction.
    @usableFromInline static let constantOperand: UInt32 = 1 << 26
    /// FP D bit, and the d.fnop word (shrd r0,r0,r0, six-bit opcode 101100, with D set).
    @usableFromInline static let dualBit: UInt32 = 1 << 9
    @usableFromInline static let fnopDual: UInt32 = 0b101100 << 26 | dualBit

    // MARK: i860 XP (N11) additions (data book 240874-001, figures 2.5, 2.7, 2.13)

    /// epsr: parity/bus error flags, bus error in supervisor, trap on delayed instruction,
    /// trap on autoincrement, trap on pipeline use, pipeline instruction, strong ordering.
    @usableFromInline static let epsrPEF: UInt32 = 1 << 15, epsrBEF: UInt32 = 1 << 16
    @usableFromInline static let epsrBS: UInt32 = 1 << 25, epsrDI: UInt32 = 1 << 26
    @usableFromInline static let epsrAI: UInt32 = 1 << 27, epsrPT: UInt32 = 1 << 28
    @usableFromInline static let epsrPI: UInt32 = 1 << 29, epsrSO: UInt32 = 1 << 30
    /// The N10's read-only epsr fields plus SO.
    @usableFromInline static let epsrFixedN11: UInt32 = epsrFixed | epsrSO
    /// fsr LRP0 (bit 25); with LRP1 (the N10's LRP, bit 26) it gives the last pfld size.
    @usableFromInline static let fsrLRP0: UInt32 = 1 << 25
    /// Directory-entry bit 7 on the N11: the entry maps a 4 MB page directly.
    @usableFromInline static let pdeLargePage: UInt32 = 1 << 7
}
