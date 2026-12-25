# The processor itself, from Chapters 3, 4 and 7

> `Sequencing-rewrite.md` describes the present trap entry and return, dual-instruction mode,
> KNF and delay slots, and lists what changed. Where the two differ, it is the later record.

`Sources/Core.swift` is the state and the public interface; `Execution.swift` is
the cycle, `Traps.swift` the traps, `InstructionFetch.swift` the fetch and
`AddressTranslation.swift` the address translation. The instructions live in the
files beside them.

## Reset — Table 7-2

Section 7.8 and the table under it say exactly what a reset leaves:

> When the i860 microprocessor is reset, execution begins in single-instruction
> mode at address 0xFFFFFF00. This is the same address as for other traps. The
> reset trap can be distinguished from other traps by the fact that no trap bits
> are set. The instruction cache is flushed. The bits DPS, BL, and ATE in
> dirbase are cleared. CS8 is initialized by the value at the INT pin just
> before the end of RESET. The read-only fields of the epsr are set to identify
> the processor, while the IL, WP, PBM, and BE bits are cleared. The bits U, IM,
> BR, and BW in psr are cleared. All other bits of psr and all other register
> contents are undefined.

Table 7-2 leaves the integer and floating-point registers, `fir`, `fsr`,
`db`, KR, KI and MERGE undefined, and requires both caches to be flushed.
The implementation chooses zero for undefined state and reconstructs the CPU
value on reset; it no longer uses diagnostic register patterns.

`reset(interruptPin:)` takes the pin because that is what CS8 follows. It
defaults to asserted: on the NeXTdimension the pin is held that way, and the
board boots out of its byte-wide EEPROM.

## A trap — section 7.2

The nine steps, in the order the manual lists them, are the order `takeTrap`
performs them:

1–4. The old U and IM are copied into PU and PIM and then cleared — "sets IM to
zero (interrupts disabled). This guards against further interrupts until the
trap information can be saved."

5. "If the processor is in dual instruction mode, it sets DIM; otherwise DIM is
   cleared."
6. "If the processor is in single-instruction mode and the next instruction will
   be executed in dual-instruction mode or if the processor is in
   dual-instruction mode and the next instruction will be executed in
   single-instruction mode, DS is set; otherwise, it is cleared."
7. The trap-type bits are set by whatever asked for the trap — IT, IN, IAT, DAT,
   FT in the psr, IL and OF in the epsr.
8. "An address is placed in the fault instruction register (fir) … In
   single-instruction mode, the address in fir is the address of the trapped
   instruction itself. In dual-instruction mode, the address in fir is that of
   the floating-point half of the dual instruction." A trap taken in a delay
   slot names the delay slot.
9. "Clears the BL bit of dirbase and deasserts LOCK#."

Then "the processor begins executing the trap handler by transferring execution
to virtual address 0xFFFFFF00. The trap handler begins execution in
single-instruction mode."

`bri` is the way back: section 4.2.4.6 says "the i860 microprocessor copies the
psr PU bit into the U bit when an indirect branch is executed and one of the
trap bits is set", and section 7.2.3 adds that the handler must leave "at least
one of the trap bits set" for that to happen. DIM and DS are read back the same
way.

## The bus lock — page 3-6

> When BL (Bus Lock) is set, external bus accesses are locked. … A trap that
> occurs during a locked sequence immediately clears BL and the LOCK# signal and
> sets IL in epsr. In this case the trap handler should resume execution at the
> beginning of the locked sequence.

IL is epsr bit 13. Two more rules follow the same bit: `lock` "disables
interrupts until the bus is unlocked", so the interrupt trap is held off while
BL is set; and section 4.2.4.5 says the processor sets the accessed bit of a
page "except during a locked sequence, when a trap occurs instead", which
section 7.6 lists among the causes of a data-access fault.

All three are implemented. `lock` and `unlock` themselves do not set BL in this
core — there is no LOCK# pin to assert — so the rules are reached only when
software writes BL with `st.c dirbase`.

## Address translation — Chapter 4

Two levels of tables. The top ten bits of the address index the directory whose
base dirbase holds, the next ten index the page table the directory entry points
at, the last twelve are the offset in the frame.

Section 4.2.4.6 gives the protection rules, and they are one function here used
by the TLB hit and by both levels of the walk:

> When at user level, a read or write of a supervisor-level page causes a trap.
> When at user level, a write to a page whose W bit is not set causes a trap. …
> When the i860 microprocessor is executing at supervisor level, all pages are
> readable. Whether a page is writable depends upon the write-protection mode
> controlled by WP of epsr: WP=0, all pages are writable; WP=1, a write to a
> page whose W bit is not set causes a trap.

Section 4.2.4.5 gives the accessed and dirty bits:

> The i860 microprocessor sets the corresponding accessed bits in both levels of
> page tables before a read or write operation to a page. The processor tests
> the dirty bit in the second-level page table before a write … The dirty bit in
> directory entries is not tested by the i860 microprocessor. … When a data- or
> instruction-access fault occurs, the trap handler sets the D bit if an
> allowable write is being performed, then reexecutes the instruction.

So: A is written back at both levels; D is never written by the processor, and a
write to a page with D clear faults.

### The ten steps, and why both levels are checked

Section 4.2.5 writes the walk out as an algorithm, and this core follows it step
for step:

1. read the directory entry at `DTB:DIR:00`;
2. absent → fault;
3. not writable, and the access is a write, and either user mode or WP → fault;
4. not user, and the processor is in user mode → fault;
5. accessed bit clear **and the bus was locked** → fault, "the trap allows
   software to set A to one and restart the sequence";
6. accessed bit clear and the bus was not locked → set it and store the entry
   back;
7. locate the second-level entry at `PFA1:PAGE:00`;
8. "perform the P, A, W, and U checks as in steps 3 through 6 with the
   second-level PTE";
9. dirty bit clear and the access is a write → fault;
10. the physical address is `PFA2:OFFSET`.

Step 8 is the one worth dwelling on, and section 4.2.4.7 says why: "for any one
page, the protection attributes of its page directory entry may differ from
those of its page table entry. The i860 microprocessor computes the effective
protection attributes for a page by examining the protection attributes in both
the directory and the page table."

So a supervisor-only directory entry refuses a user-level page beneath it, and a
read-only directory entry refuses a write to a writable page beneath it. The
checks are the same at both levels, which is why they are one function here.

Two asymmetries follow from the step numbers rather than from anything stated
outright. The dirty bit is tested once, at step 9, after both levels — which is
the same thing section 4.2.4.5 says in words, "the dirty bit in directory
entries is not tested by the i860 microprocessor". And the accessed bit is
written at *both* levels, at steps 6 and 8.

`TranslationAlgorithmTests` puts the two levels in disagreement, which is the
only way to tell a core that checks both from one that checks the second and
trusts the first — including the case where the first access walks the tables
and the second finds what the walk left in the TLB, where what is cached has to
be the combination and not the page alone.

The functional core uses a 64-entry direct-mapped software translation cache,
with full virtual-page tags and separate permission flags. Collisions replace
one slot. This is an implementation policy, not a model of hardware RC/RB
cache-test operation. Reset and ITI invalidate it; loading a directory base
alone does not. See `Specification-rewrite.md` for the rewrite's scope and
verification record.

## Fetching

Instructions are fetched in aligned pairs, which is also how dual-instruction
mode sees them. In CS8 mode the pair is eight byte-reads instead: "when CS8
(Code Size 8-Bit) is set, instruction cache misses are processed as 8-bit bus
cycles" (page 3-7). CS8 "can not be set by software; hardware sets this bit at
initialization time. It can be cleared by software (one time only)".

The one subtlety the same page states, and the board depends on:

> A nondelayed branch to code in 64-bit memory should directly follow the st.c
> instruction that clears CS8, in order to make the transition from 8-bit to
> 64-bit memory occur at the correct time.

Protection on a fetch is checked only when the fetch reaches memory: "protection
checking for instruction accesses occurs only during instruction fetches from
external memory (i.e., I-cache miss)" (section 7.5).

## Byte order

BE in the epsr, bit 23: "normally (i.e. when BE is clear) the i860
microprocessor operates in little endian mode, in which the addressed byte is
the low-order byte. When BE is set (big endian mode), the low-order three bits
of all load and store addresses are complemented, then masked to the appropriate
boundary for alignment." An instruction fetch is not a load and is not affected.

The board's own wiring is the other half of this and is not in the manual: the
NeXTdimension reverses the i860's byte lanes within each 64-bit granule, which
is why a 64-bit operand's upper word comes first on the bus and why page-table
entries are read at `address ^ 4`. The board's specification has the rule for
every kind of access (MacXT, `Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md`,
section 4.13).

## The data breakpoint — section 3.5

> The data breakpoint register (db) is used to generate a trap when the i860
> microprocessor accesses an operand at the address stored in this register. The
> trap is enabled by BR and BW in psr. When comparing, a number of low order
> bits of the address are ignored, depending on the size of the operand. For
> example, a 16-bit access ignores the low-order bit of the address when
> comparing to db; a 32-bit access ignores the low-order two bits. This ensures
> that any access that overlaps the address contained in the register will
> generate a trap. The trap occurs before the register or memory update by the
> load or store instruction.

`breaksOn` is that comparison: both the address and db are masked to the
operand's width, which makes them equal exactly when db is one of the addresses
the operand spans — which is how section 7.6 states the fault. BR guards reads
and BW writes, and a reset clears both (Table 7-2), so nothing is watched until
software asks.

The check is made in `dataAddress`, before the access and before the register is
written, which is where the manual puts it. Every data access therefore passes
its operand width in: one, two or four bytes for `ld.x` and `st.x`, four, eight
or sixteen for `fld`, `fst` and `pfld`, and eight for `pst.d`, which writes the
eight bytes of a double however few of them the pixel mask enables.

## Dual-instruction mode, checked against section 6.8

Section 6.8 and its two subsections define the mode, and `ModeSchedule` is written from them:
it counts the pairs the manual still promises.

**The transitions.** "If the i860 microprocessor is executing in
single-instruction mode and encounters a floating-point instruction with the
D-bit set, one more 32-bit instruction is executed before dual-mode execution
begins. If the i860 microprocessor is executing in dual-instruction mode and a
floating-point instruction is encountered with a clear D-bit, then one more pair
of instructions is executed before resuming single-instruction mode." That
asymmetry — one *instruction* on the way in, one *pair* on the way out — is
why a D bit met in single mode promises one pair and one met in dual mode promises two.

**`fnop` is a core instruction wearing a floating-point hat.** "The recommended
floating-point NOP for dual-instruction mode is shrd r0,r0,r0 … Even though this
is a core instruction, bit 9 is interpreted as the dual-instruction mode control
bit … Traps are not reported on fnop. Because it is a core instruction, d.fnop
cannot be used to initiate entry into dual-instruction mode." All three hold
here: the `fnop` encoding is recognised by its exact word, it holds the mode open
without being able to open it, and it reports no deferred exception because
reports are made by opcode 0x12 and the two stores, which it is not.

### Which half runs first, and why the manual settles it

Section 6.8.1 lists five interactions between the halves of a pair, and three of
them are about ordering:

> 2. If an ixfr, fld, or pfld loads the same register as a source operand in the
> floating-point instruction, the floating-point instruction references the
> register value before the load updates it.
> 3. An fst or pst that stores a register that is the destination register of the
> companion pipelined floating-point operation will store the result of the
> companion operation.
> 4. An fxfr instruction that transfers to a register referenced by the companion
> core instruction will update the register after the core instruction accesses
> the register.

Rules 2 and 3 want the floating-point half to go first; rule 4 wants the core
half to. They cannot both be had — and the manual resolves it itself, in the
next subsection: restriction 6 says that when the floating-point operation is
`fxfr`, the core instruction "cannot be ld, ld.c, st, st.c, call, calli, ixfr, or
any instruction that updates an integer register". Rule 4 describes a pairing
programmers are forbidden to write. So the floating-point half goes first, which
satisfies both rules that govern code anyone may write, and rule 4's case is
simply not modelled.

That is worth writing down because the opposite choice looks equally defensible
until restriction 6 is read.

### The condition code, twice over

Two of the five rules concern CC, and between them they explain the one piece of
state in this core that exists for dual mode alone:

> 1. If one of the branch-on-condition instructions bc or bnc is paired with a
> floating-point compare, the branch tests the value of the condition code prior
> to the compare.
> 5. When the core instruction sets CC and the floating-point instruction is
> pfgt, pfle or pfeq, CC is set according to the result of the pfgt, pfle or
> pfeq.

The compare runs first. Its verdict is held in `PairNotes` and written to psr when the core half
has ended, which gives both rules: the branch still reads the older CC, and the compare's CC
replaces any the core half wrote. `DualInstructionModeTests` checks each rule separately.

## Alignment — section 7.6

The second cause of a data-access fault is "a memory operand is misaligned (is
not located at an address that is a multiple of the length of the data)", and
Appendix A repeats it under each load and store: "if the operand is misaligned,
a data-access trap results". `isMisaligned` is that test, made in `dataAddress`
on the same width the breakpoint uses, so the trap is taken before the access.

This one was worth an experiment. This package at first did not
model alignment traps at all, and it was not obvious that NeXT's software never
makes a misaligned access — if it did, turning the trap on would stop the board
dead. It does not: with the trap in place all four headless boots still reach
the Workspace. Section 7.6 is now modelled in full.

## What a second pass found: KNF and the delay slot

Chapter 3's description of the psr gives KNF's whole rule:

> When KNF (Kill Next Floating-Point Instruction) is set, the next floating-point
> instruction is suppressed (except that its dual-instruction mode bit is
> interpreted). A trap handler sets KNF if the trapped floating-point instruction
> should not be reexecuted. … KNF is automatically reset by the i860
> microprocessor when the instruction has been successfully bypassed. It is
> possible that the core instruction may cause a trap when the floating-point
> instruction is suppressed. In this case KNF remains set, permitting retry of
> the core instruction.

Three things to get right, and this core had two of them. The dual-instruction
bit is read before the suppression, so a killed instruction can still change the
mode; and a core instruction that traps beside a suppressed one leaves KNF set.

The third is the delay slot of a branch paired with the suppressed instruction: it still runs.
KNF kills one instruction and is cleared as that instruction is bypassed, before the slot starts.

`KillNextFloatingPointTests` pins all three: one instruction bypassed and only
one, the delay slot after a suppressed instruction running, and a floating-point
delay slot being the one killed when KNF is still live.

## Two more rules this pass checked

* **Reset leaves supervisor mode** — section 7.9: "after a RESET the i860
  microprocessor starts execution at supervisor level (U = 0)". The psr is
  cleared, so U is zero.
* **Several trap bits at once** — section 7.2: "several bits may be set if the
  corresponding trap conditions occur simultaneously". Nothing here clears a
  trap bit another unit set in the same cycle.

## What is not modelled

* The data cache's virtual tags. The XR's 8 KB data cache is modelled
  (Sources/DataCache.swift), tagged by bus address, and only where the board
  asserts KEN#; by default nothing is cached.
* Timing. One cycle is one instruction, or the two of an aligned pair; Appendix
  C's cycle counts are not modelled.
* Hardware RC/RB cache-test operation is not modelled by the software TLB.
* This document is not a claim of complete Chapters 3–7 conformance. The
  rewrite record lists retained FP representation and sequencing limitations.
