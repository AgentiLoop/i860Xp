# i860Xp — Functional Specification and Implementation Notes

## Evidence status

**Superseded in part.** Parts 3.3, 3.4, 6, 8.1-8.3, 9.2-9.9, 10.4 and 11.6-11.8 describe a
sequencing design that has since been replaced. `Sequencing-rewrite.md` is the present record.
Source files no longer claim to be written from this document.

This document describes an earlier source-tree snapshot; it is not an independently
maintained clean-room input or a certification of authorship. Its former title was
“i860Xp — Clean-Room Functional Specification”. Source headers saying “written from
this specification only” are historical assertions, not evidence of an unexposed
specification/implementation boundary. Those assertions have not been reconstructed
from author records in this follow-up.

The inventories, line counts, internal names, test counts and unmodelled-feature list
below are historical, not a current API or coverage inventory. The source-directory
listing inspected for this follow-up contains 33 Swift files. In particular, the old
N10-only descriptions must not be applied to N11 bus faults or caches without checking
the implementation and `N11-model.md`. No claim is made that every section below has
been revalidated.

This document mixes architectural requirements, board-adapter conventions and host
implementation choices. **[Policy]** marks a choice where present; absence of that
marker does not establish that Intel requires the behavior. Tests of emulator policy
and differential tests are regression evidence, not independent hardware or provenance
oracles. The statement in §1.4 that every test comes from a cited Intel sentence is
not a valid characterization of the present suite.

Reference leads: Intel's *i860 Microprocessor Programmer's Reference Manual*
(240329-003, archive filename December 1989; scan title page marked 1990), and the
May 1991 family edition. Only the passages explicitly listed in
`Independent-evidence-review.md` were independently checked in this follow-up.
See that record for requirement/policy distinctions, verification and remaining gaps.


Conventions: bit 0 is least significant. `opword` is a 32-bit instruction word.
"Trap is raised" always means: the named psr trap-type bit is set **and** the
per-instruction "trap pending" obligation is set (§3.4); the trap itself is taken at
the end of the instruction (§4).

---

## Part 1 — File inventory

### 1.1 Package / meta

| File | Purpose |
|---|---|
| `Package.swift` | Swift 6 package `i860Xp`, macOS 13+, one library product `i860Xp`, one test target `i860XpTests`. No dependencies. |
| `README.md` | Overview, usage, implemented/not-implemented list, deliberate departures, speed notes. |
| `LICENSE`, `NOTICE` | MIT licence; provenance statement (written from Intel 240329-003). |

### 1.2 Library sources (`Sources/`)

| File | Lines | Responsibility |
|---|---|---|
| `Bus.swift` | 45 | Public `i860XpBus` protocol: the memory/device interface a host machine implements. |
| `Core.swift` | 499 | Public `i860Xp` processor value: all architectural + bookkeeping state, public API, and thin forwarding wrappers to the other files. |
| `Storage.swift` | 144 | Fixed-size inline tables (`Four`, `Eight`, `Table`), the six-field `ControlRegisters`, and `InstructionPair` (an pairCache line). |
| `ProcessorConstants.swift` | 194 | Every bit mask and magic number (psr/epsr/dirbase/fsr fields, PTE bits, opcodes, trap address, watchdog limit, pairCache geometry). |
| `ProcessorRegisters.swift` | 54 | Register-file write rules (r0, f0/f1 hard-wired), double-register access, psr/OF/CC setters. |
| `ProcessorReset.swift` | 53 | RESET, cache/TLB invalidation, and `hasSameState` comparison. |
| `ExecutionState.swift` | 23 | Host-side per-instruction and cross-instruction obligation flags. |
| `PipelineState.swift` | 56 | One floating-point pipeline stage; the overflow/underflow/inexact status record. |
| `Execution.swift` | 146 | `run`, the cycle (fetch-a-pair, issue, end-of-cycle steps), KNF, dual-mode latch machine, interrupt sampling, delay-slot execution. |
| `InstructionFetch.swift` | 66 | Instruction cache (2-way sets), uncached fetch incl. CS8 boot-ROM assembly, debugger fetch. |
| `InstructionFields.swift` | 33 | Field extraction: src1/src2/dest, 16-bit immediate, split immediate, 26-bit branch offset. |
| `Instructions.swift` | 123 | Primary opcode decoder (`InstructionDecoder.execute`). |
| `IntegerInstructions.swift` | 116 | Operand fetch (leftOperand/rightOperand), logical, add/sub with OF/CC rules, shifts incl. shrd. |
| `ControlTransfers.swift` | 175 | br, call, bc, bnc, bc.t, bnc.t, bte, btne, bri, calli, bla, and the core escape (lock/unlock/calli/intovr). |
| `ControlInstructions.swift` | 91 | ld.c and st.c with user-mode protection, fir read rule, ITI, fsr U-bit restore. |
| `MemoryInstructions.swift` | 313 | ld.x, st.x, ixfr, fld/pfld, fst, pst.d (pixel mask), flush; offset-masking rules. |
| `MemoryAccess.swift` | 116 | Data breakpoint, alignment check, data address translation with "recent page" shortcut, byte-order lane swizzle, wide-operand word placement. |
| `AddressTranslation.swift` | 133 | Two-level page walk, protection rules, A/D bits, TLB use, fault recording. |
| `TranslationCache.swift` | 53 | 64-entry direct-mapped TLB; `RecentPage` one-entry shortcut. |
| `Traps.swift` | 86 | lock/unlock state machine and watchdog, trap entry, bus-lock release, return-from-trap mode restore, unrecognised instruction. |
| `FloatingPoint.swift` | 78 | FP opcode (0x12) sub-decoder; S/R/P bit helpers; result-stage builder. |
| `FloatingPointAdder.swift` | 182 | fadd/fsub, famov, fix/ftrunc, pfgt/pfle/pfeq. |
| `FloatingPointMultiplier.swift` | 145 | fmul/pfmul/pfmul3.dd, fmlow.dd, frcp, frsqr. |
| `FloatingPointPipelines.swift` | 119 | Adder/multiplier/graphics pipeline advance, scalar flush rule, ARP/MRP, restored-status publication. |
| `FloatingPointExceptions.swift` | 192 | Source-exception detection, result-status computation, deferred result-exception reporting. |
| `Rounding.swift` | 115 | Directed rounding on top of host round-to-nearest; narrowing; float→int32 conversion. |
| `GraphicsInstructions.swift` | 155 | fxfr, fiadd/fisub, faddp, faddz, fzchkl/fzchks, form; MERGE register. |
| `DualOperations.swift` | 127 | pfam/pfsm/pfmam/pfmsm: the 16 data-path routings, KR/KI/T special registers. |

### 1.3 Documentation (`Documentation/`) — research notes, not normative

| File | Content (from its heading) |
|---|---|
| `Processor-core.md` | Reset, traps, paging, fetch, byte order (manual ch. 3, 4, 7). |
| `Core-unit-instructions.md` | Core unit, Appendix A flag rules, Table 5-1. |
| `Floating-point-unit.md` | Pipelines, Table 6-2, graphics unit, §7.4. |
| `Bus-and-storage.md` | The bus protocol and storage tables. |
| `Verification.md` | Appendix D, fuzzing, manual programs, 2nd edition. |
| `Headless-boot-matrix.md` | Four-way NeXTSTEP/OPENSTEP boot check (external, MacXT). |
| `Specification-rewrite.md` | Record of the specification-guided rewrite of twelve core areas. |

Note: several of these docs still name pre-split files (`i860Xp.swift`,
`i860Xp+Instructions.swift`, `i860Xp+FloatingPoint.swift`, `i860XpBus.swift`,
`i860XpStorage.swift`) that no longer exist.

### 1.4 Tests (`Tests/`)

`Support.swift` provides the test harness (§13). Each other file is a test suite;
the count is the number of `@Test`/`func test` occurrences. Descriptions come from the
file's header comment; where there is none (marked *), only the suite name was read.

| File | # | Subject |
|---|---|---|
| AddressOffsetTests | 8 | How much of an immediate offset reaches the address adder (Appendix B). |
| BenchmarkTests | 1 | Opt-in speed benchmark (`i860Xp_BENCH=1`). |
| BypassPrecisionTests* | 3 | Pipeline bypass with mismatched precision. |
| ControlRegisterProtectionTests | 5 | Table 5-1 user-mode st.c protection. |
| CoreTests | 15 | Byte lanes, OF/CC, general core. |
| DataTypeTests | 4 | Chapter 2 data-type rules. |
| ShadowRewriteTests* | 2 | Delay-slot execution. |
| DualInstructionModeTests | 9 | §6.8 dual-instruction mode. |
| DualRoutingTests* | 1 | Table 6-2 routing. |
| DualSourceExceptionTests* | 5 | Source exceptions on resolved dual-op inputs (T/KR/KI, bypass). |
| EfficiencyRegressionTests* | 7 | Performance regressions. |
| ExecutionSequencingTests* | 7 | Cycle/issue sequencing, KNF. |
| ExecutionStateTests* | 2 | ExecutionState flags. |
| FloatingPointPipelineTests | 6 | fix/ftrunc 64-bit results; fmlow. |
| FloatingPointTests | 18 | FP arithmetic, f31 edge cases, quad loads/stores. |
| GraphicsUnitTests | 9 | §6.6 graphics unit. |
| InstructionFetchRewriteTests* | 3 | Instruction cache / CS8 fetch. |
| InstructionFuzzTests | 3 | Arbitrary-word invariants (r0/f0/f1 zero, no halt, aligned pc). |
| InterlockTests | 5 | §5.14 lock sequence, §7.3 watchdog. |
| KillNextFloatingPointTests | 3 | KNF. |
| ManualProgramTests | 3 | Manual's example programs (Ex. 8-1, 8-2). |
| MultiplierHistoryTests* | 4 | Multiplier depth transitions. |
| OpcodeMapTests | 1 | Every opcode value vs Appendix B's REG-format table. |
| PagingTests | 11 | Paging with directory at $10000. |
| PipelinePreemptionTests | 4 | §7.9 pipeline preemption. |
| ResetEfficiencyTests* | 2 | Reset cost. |
| RestoredPipelineStatusTests* | 8 | fsr U-bit restored status. |
| ResultExceptionEfficiencyTests* | 2 | Result-exception cost. |
| ResultExceptionTests | 13 | §7.4.2 deferred result exceptions. |
| ScalarPipelineTests | 6 | §6.2.4 scalar/pipelined transition. |
| SecondEditionTests | 4 | Facts checked against the May 1991 edition. |
| SourceExceptionTests | 10 | §7.4.1 source exceptions, SE bit. |
| SpecialRegisterStorageTests* | 7 | KR/KI/T storage format. |
| StateComparisonEfficiencyTests* | 2 | hasSameState cost. |
| TranslationAlgorithmTests | 8 | §4.2.5 walk steps. |
| TranslationCacheTests* | 4 | TLB. |
| TrapEfficiencyTests* | 2 | Trap cost. |

The test suite is the acceptance oracle: each test is written from a sentence of the
Intel manual and cites it.

---

## Part 2 — Public interface

### 2.1 `i860XpBus` (Bus.swift)

A host type conforming to this protocol is passed `inout` to the processor.
All methods are mutating (a device read may have side effects). Accesses never fail:
unmapped reads return 0, unmapped writes are ignored; the processor has no bus-error
trap.

| Member | Meaning |
|---|---|
| `readByte(at: UInt32) -> UInt8` | Board byte at address. |
| `readWord(at:) -> UInt16` | 16-bit value whose **most significant** byte is at `address`. |
| `longRead(at:) -> UInt32` | 32-bit value, MSB at `address`. |
| `writeByte/Word/Long(_:at:)` | Matching writes, MSB-first. |
| `readBootByte(at:) -> UInt8` | One boot-ROM byte; used for every instruction fetch while CS8 is set. |
| `interruptRequest: Bool { get }` | Level of the INT pin. Default implementation: `false`. |
| `needsAttention: Bool { get }` | Host flag; when true, `run` returns after the current cycle. Default: `false`. |

The bus always sees board (MSB-first) addressing; the processor applies its own byte
order before calling it (§8.6).

### 2.2 `i860Xp` (Core.swift) — public members

* `struct i860Xp: Sendable` with `init()` (all zero, see §3 for initial values).
* `enum ControlRegister: Int { fir = 0, psr, dirbase, db, fsr, epsr }`.
* `var pc: UInt32` — initial `0xFFFF_FF00`.
* `var isHalted: Bool` — initial **true**; only `reset` clears it.
* `var executed: UInt64` — instructions counted since reset (includes KNF-skipped ones
  and failed fetches).
* `var lastFaultAddress: UInt32` — the last virtual address given to the page
  translator (diagnostic only; not an i860 register).
* `subscript(r: Int) -> UInt32` — get returns register `index & 31` (r0 always 0);
  set writes `index & 31`, ignored for 0.
* `subscript(f: Int) -> UInt32` — same for FP registers; writes to f0/f1 ignored, they
  read 0.
* `subscript(_: ControlRegister) -> UInt32` — raw get/set, **no** masking or protection.
* `var bigEndian: Bool` — epsr BE bit (bit 23).
* `mutating func reset(interruptPin: Bool = true)` — §5.
* `func hasSameState(as: i860Xp) -> Bool` — §5.3.
* `mutating func run<B: i860XpBus>(memory: inout B, instructions: Int) -> Int`
  (discardable) — §6.1.
* `mutating func cycle<B: i860XpBus>(memory: inout B)` — one cycle, §6.2. Does **not**
  check `isHalted`.
* `mutating func instruction<B>(at: UInt32, memory: inout B) -> UInt32?` — debugger
  fetch, §7.4.

---

## Part 3 — State model

### 3.1 Architectural state

| State | Width | Notes |
|---|---|---|
| `pc` | 32 | |
| r0..r31 | 32 each | r0 reads 0; writes ignored. |
| f0..f31 | 32 each | f0, f1 read 0. A double in fN is the pair (fN = low 32 bits, fN+1 = high 32 bits). Reading a double at f31 yields only f31 in the low half (high half 0). Writing a double at f31 writes only the low half. Double writes to index 0 or 1 are ignored entirely. |
| fir, psr, dirbase, db, fsr, epsr | 32 each | Control register numbers 0..5. Numbers 6, 7 read 0, writes ignored. |
| KR, KI, T | 64 each | Dual-operation constant/temporary registers (format §10.7). |
| MERGE | 64 | Graphics merge register. |
| Adder pipe A0, A1, A2 | stage | A2 = last stage. |
| Multiplier pipe M0, M1, M2 | stage | Last stage is M1 (depth 2) or M2 (depth 3). |
| `multiplierDepth` | int | 0 = never established, else 2 or 3. |
| Load pipe L0, L1, L2 | stage | L2 = last. |
| Graphics stage G | stage | One stage. |

A **stage** (PipelineState.swift) holds: a 64-bit `value`, a `double` flag, and an
optional 32-bit `restoredStatus` (nil = none).
* *set single (bits32)*: value := (value's existing high 32 bits) | bits32;
  double := false; restoredStatus := nil. **[Policy]** high half is preserved.
* *set double (bits64)*: value := bits64; double := true; restoredStatus := nil.
* *load(other)*: if other.double then set double(other.value) else set single(low 32
  of other.value); then restoredStatus := other.restoredStatus.
* Plain stage-to-stage moves (A2 := A1 etc.) copy all three fields verbatim.
* Reading a stage "as double" returns `value`; "as single" returns low 32 bits,
  regardless of the stage's `double` flag. **[Policy]** (precision mismatch on bypass
  is undefined in the manual; raw bit lanes are exposed).

A **result status** record holds three booleans: overflow, underflow, inexact;
"clean" = all false.

### 3.2 Bit assignments (ProcessorConstants.swift)

psr: BR 0, BW 1, CC 2, LCC 3, IM 4, PIM 5, U 6, PU 7, IT 8, IN 9, IAT 10, DAT 11,
FT 12, DS 13, DIM 14, KNF 15, SC bits 21..17, PS bits 23..22, PM bits 31..24.
* Trap-type bits = IT|IN|IAT|DAT|FT = `0x0000_1F00`.
* Supervisor-only psr bits = `0x0000_FFF3` (everything in 15..0 except CC and LCC).

epsr: IL 13, WP 14, INT 17, BE 23, OF 24. Read-only (to st.c) mask `0x003E_1FFF`.

dirbase: ATE 0, BL 4, ITI 5, CS8 7, directory base = bits 31..12.

fsr: FZ 0, TI 1, RM bits 3..2 (0 nearest, 1 down, 2 up, 3 toward zero), U 4,
FTE 5, SE 8, MU 9, MO 10, MI 11, AU 13, AO 14, AI 15, RR bits 21..17, LRP 26,
IRP 27, MRP 28, ARP 29. Sticky-inexact bit 7 is set by restored-status publication
(§10.4). st.c-writable mask `0x003E_01EF`. Adder restore mask `0x01C1_E000`;
multiplier restore mask `0x0000_1E00`.

PTE: P 0x01, W 0x02, U 0x04, WT 0x08, CD 0x10, A 0x20, D 0x40; frame = bits 31..12.

Instruction: opcode bits 31..26; bit 26 = "constant operand" (I) for REG format;
FP: P bit 10, D bit 9, S bit 8 (source double), R bit 7 (result double),
FP op bits 6..0. FP opcode value in top six bits: `0x4800_0000`. `d.fnop` word:
`0xB000_0200`.

Other constants: trap/reset address `0xFFFF_FF00`; lock watchdog limit 33;
instruction cache 512 lines.

### 3.3 Bookkeeping state (not architectural)

* `dualEnabled`, `dualContinues` booleans. Derived `dim`: 0 (none) if !enabled;
  1 (temp) if enabled && !continues; 2 (full) if enabled && continues. Assigning dim
  sets enabled := dim≠0, continues := dim==2.
* `dimCC`, `dimCCValid` — CC captured by an FP compare in a dual pair (§9.6, §10.5).
* `delaySlotPC` — address of the delay slot currently executing.
* Pending adder status, pending multiplier status, `resultRegister` (int),
  `resultIsWide` (bool) — §10.3.
* Interlock state ∈ {none, locked, unlocked}; `interlockAge` (int). "Interlocked" =
  state ≠ none.
* Instruction cache (§7.2), TLB and two recent-page entries (§8.3).

### 3.4 ExecutionState (ExecutionState.swift)

Per-instruction flags, cleared by *beginInstruction*: `trapPending`,
`trapInDelaySlot`, `externalTrap`, `redirected`, `fetchFailed`.
Persistent flags (survive instruction boundaries): `trapAddressUnread`,
`skippedFloatingPoint`, `dualRequested`.
"A trap is pending" ≡ trapPending ∨ trapInDelaySlot ∨ externalTrap.

### 3.5 Storage (Storage.swift) — implementation freedom

This package stores register files, pairCache and TLB as fixed inline arrays whose
indices are masked to the (power-of-two) size, purely for speed. Only the observable
rules matter: index masking (`& 31` for registers), control registers 6/7 read 0, and
byte-wise equality for `hasSameState`. An pairCache line holds a 64-bit pair, a 32-bit
virtual address tag (all-ones = empty).

---

## Part 4 — Register helpers (ProcessorRegisters.swift)

* **setR(i, v)**: ignored if i == 0.
* **setFS(i, v)**: ignored if i ≤ 1.
* **fPair(i)**: low = f[i]; if i < 31, high = f[i+1] else 0; return high<<32 | low.
* **setFPair(i, v)**: ignored if i ≤ 1; f[i] := low 32; if i < 31, f[i+1] := high 32.
* **setOF(b)**: epsr bit 24.
* **setCC(b)**: if `dimCCValid` is true the write is **suppressed**; else psr CC := b.
  (Used by all core-unit CC writers. FP compares write psr CC directly, §10.5.)

---

## Part 5 — Reset and state comparison (ProcessorReset.swift)

### 5.1 reset(interruptPin = true)
1. Replace the whole processor with a freshly initialised value (all registers,
   control registers, pipelines, KR/KI/T/MERGE, bookkeeping, statuses, pairCache, TLB,
   recent pages, counters = 0/empty; pc = 0xFFFF_FF00). **[Policy]** undefined
   registers become zero.
2. dirbase := CS8 (0x80) if `interruptPin`, else 0.
3. epsr := `0x0004_0701` (type 1 in bits 7..0, stepping 7 (D0) in bits 12..8, bit 18 set).
4. isHalted := false.

### 5.2 Invalidation
* *Invalidate pairCache*: all lines empty.
* *Invalidate TLB*: all 64 entries empty **and** both recent-page entries forgotten.

### 5.3 hasSameState(as other)
True iff all equal: pc; the six control registers; the full ExecutionState (all 8
flags); dim, dimCC, dimCCValid; KR, KI, T, MERGE; A0–A2; multiplierDepth; M0–M2;
L0–L2; G (stage equality includes restoredStatus); isHalted; all 32 r and 32 f
registers. **Not** compared: delaySlotPC, executed, lastFaultAddress, pending
FP statuses / resultRegister / resultIsWide, interlock state and age, pairCache, TLB,
recent pages. Purpose: host detects an idle loop.

---

## Part 6 — Execution loop (Execution.swift)

### 6.1 run(memory, instructions: n)
**[Policy; rechecked]** If halted or n ≤ 0 return 0. Record start = executed. Run a
full first cycle even when `bus.needsAttention` is already true; subsequent work stops
when the budget has been reached or attention is requested. Return the number of
instructions counted. The budget is a stop threshold, not an exact issue limit:
an entered aligned pair completes, including any delayed transfer's delay slot(s).
The overshoot is therefore not limited to one instruction. A high-word delayed branch
in dual mode can count three instructions for a budget of one. The cache/trace fast
paths are not described by the historical cycle-only pseudocode below.

Intel §6.8 (pp. 6-40–6-42) defines dual pairs and transitions, not a Swift run budget
or single-mode batching. `ExecutionPolicyTests.swift` tests this host contract;
`Independent-evidence-review.md` records its boundaries and evidence limitations.

### 6.2 cycle(memory)
1. beginInstruction (clear per-instruction flags); dimCCValid := false;
   origin := pc.
2. Fetch the aligned pair containing origin through the instruction cache (§7.1).
3. **Fetch failed** (nil): executed += 1; take trap with saved pc = origin (§9.4).
   Go to step 5.
4. **Fetch succeeded**: if origin bit 2 is 0, `remaining` = 2 and the first word is
   the low 32 bits of the pair; else `remaining` = 1 and the word is the high 32
   bits. Loop:
   a. address := pc. *Issue* (§6.3) the word, with interpretMode = (address bit 2 == 0).
   b. If a trap is pending: if dualEnabled and address bit 2 is 1, clear
      `skippedFloatingPoint`. Take trap with saved pc = (dualEnabled ? origin :
      address). Exit loop.
   c. If `redirected`, exit loop.
   d. pc := address + 4; remaining −= 1; exit if 0; else next word (high half) and
      beginInstruction again.
   Note: **[Policy]** both words of an aligned pair are executed in the same cycle
   even in single-instruction mode; interrupts are sampled only between cycles.
5. End-of-cycle, in order: clear-KNF (§6.4), dual-mode boundary step (§6.5),
   interlock watchdog (§9.2), interrupt sampling (§6.6).

### 6.3 Issue(word, interpretMode)
1. If interpretMode, *note dual-mode request* (§6.5).
2. executed += 1.
3. If `skippedFloatingPoint` is false and the word's top six bits are opcode 0x12
   and psr KNF is set: set `skippedFloatingPoint` and return without executing.
4. Otherwise execute (§7.5 decoder).

### 6.4 KNF clear
If `skippedFloatingPoint`: clear it and clear psr KNF. (Exactly one FP instruction is
suppressed per KNF.)

### 6.5 Dual-instruction mode latches
* *Note request(word)*: dualRequested := (top six bits == 0x12 and D bit set) OR
  (word == `0xB000_0200` (d.fnop) AND dualEnabled). (d.fnop can sustain but not start
  dual mode.)
* *Boundary step*: only if pc bit 2 == 0 and (dim ≠ none or dualRequested): switch.
* *Switch*: requested := dualRequested; continuing := dualEnabled ∧ requested;
  dualEnabled := requested ∨ dualContinues; dualContinues := continuing;
  dualRequested := false.
  Effect: a request enables the next pair; once continuing, withdrawing D gives one
  trailing dual pair.
* `shadowLength` = 12 if dim ≠ none, else 8.

### 6.6 Interrupt sampling
epsr INT := bus.interruptRequest. If INT set and psr IM set and not interlocked:
set psr IN, set externalTrap, take trap with saved pc = current pc.

### 6.7 Delay slot execution (shared by delayed branches)
Given origin (the branch's address):
1. dimCCValid := false; perform the dual-mode *switch*; perform KNF clear;
   delaySlotPC := origin + 4.
2. count := dualEnabled ? 2 : 1.
3. For slot in 0..<count: pc := origin + 4·(slot+1); fetch that single word through
   the pairCache (§7.1 word); if nil, executed += 1 and stop; issue it with
   interpretMode = (slot == 0); if a trap is pending, stop.
4. On every exit, pc := origin.
The caller then decides the final pc.

---

## Part 7 — Instruction fetch and decode

### 7.1 Instruction cache (InstructionFetch.swift) — **[Policy]**, not architectural
* 256 sets × 2 lines. vaddr8 := address with low 3 bits cleared. Set index =
  (vaddr8 >> 3) & 255. Tag = vaddr8 (virtual; not keyed by U, ATE or CS8).
* Slot 0 hit → return. Slot 1 hit → swap the two slots, return.
* Miss → uncached fetch; if it fails return nil and leave the set unchanged; else
  slot1 := old slot0, slot0 := new line.
* Only reset and ITI empty it. Stores to instruction memory are **not** seen until
  ITI.
* *word(address)*: the pair, then low 32 bits if address bit 2 == 0 else high 32.

### 7.2 Uncached pair fetch
1. physical := address & ~7.
2. If ATE: physical := translate(address, data=false, write=false) & ~7 (§8.2).
   fetchFailed := (trap pending ∧ psr has IAT or DAT). If failed return nil.
3. If CS8: pair := Σ readBootByte(physical + k) << (8k), k = 0..7 (byte 0 least
   significant).
4. Else: pair := longRead(physical) << 32 | longRead(physical + 4).
   Consequence: the instruction at an 8-aligned address A is the bus long at A+4 —
   instructions are stored little-endian within the 64-bit granule on an MSB-first
   bus. Byte order (BE) does **not** affect fetch.

### 7.3 Field extraction (InstructionFields.swift)
* src1 = bits 15..11; src2 = bits 25..21; dest = bits 20..16.
* immediate = bits 15..0 sign-extended to 32.
* split immediate = 16-bit value whose bits 15..11 come from opword bits 20..16 and bits
  10..0 from opword bits 10..0, sign-extended.
* long branch offset = bits 25..0 sign-extended.

### 7.4 Debugger fetch instruction(at:)
Save ExecutionState and psr; clear trapPending, trapInDelaySlot, externalTrap,
fetchFailed; return word(address) (nil if unmapped/faulting); restore saved
ExecutionState and psr. Side effects that remain: pairCache fill, TLB fill, page-table
A-bit writes, lastFaultAddress.

### 7.5 Primary decoder (Instructions.swift)
If `fetchFailed`, do nothing. Dispatch on opcode = bits 31..26:

| Opcode | Instruction | Section |
|---|---|---|
| 00,01,04,05 | ld.b / ld.s / ld.l (01,05 = immediate) | §11.1 |
| 03,07 | st.b / st.s / st.l | §11.2 |
| 02 | ixfr | §11.3 |
| 08,09 | fld | §11.4 |
| 18,19 | pfld | §11.4 |
| 0A,0B | fst | §11.5 |
| 0F | pst.d | §11.6 |
| 0C | ld.c | §11.8 |
| 0E | st.c | §11.9 |
| 0D | flush | §11.7 |
| 10 | bri | §9.7 |
| 11 | trap → IT trap | §9.5 |
| 12 | FP escape | §10.1 |
| 13 | core escape | §9.9 |
| 14 / 15 | btne reg / btne 5-bit const | §9.6 |
| 16 / 17 | bte reg / bte const | §9.6 |
| 1A / 1B | br / call | §9.6 |
| 1C / 1E | bc / bnc | §9.6 |
| 1D / 1F | bc.t / bnc.t | §9.6 |
| 2D | bla | §9.8 |
| 20,21 / 22,23 | addu / subu | §9.1 |
| 24,25 / 26,27 | adds / subs | §9.1 |
| 28,29 / 2A,2B / 2E,2F | shl / shr / shra | §9.1 |
| 2C | shrd | §9.1 |
| 30,31,33 | and (reg), and (imm), andh | §9.1 |
| 34,35,37 | andnot, andnot imm, andnoth | §9.1 |
| 38,39,3B | or, or imm, orh | §9.1 |
| 3C,3D,3F | xor, xor imm, xorh | §9.1 |
| anything else | unrecognised → IT trap | §9.5 |

---

## Part 8 — Memory access and address translation

### 8.1 Fault recording (AddressTranslation.swift)
*accessFault(data)*: set psr DAT if data else IAT; set trapPending; the translated
address returned is 0.

*protection(entry, write, data)* → fault or allowed:
1. If entry.W == 0 and write and (psr U set or epsr WP set): fault with **DAT**.
2. Else if entry.U == 0 and psr U set: fault with DAT if data else IAT.
3. Else allowed.

### 8.2 translate(address, data, write)
1. lastFaultAddress := address.
2. TLB lookup on page number (address >> 12) (§8.4).
3. **Hit**: apply protection to the stored flags; if write and stored D == 0 → DAT
   fault; else return (frame & 0xFFFFF000) | (address & 0xFFF).
4. **Miss** — table walk:
   a. dirAddr := (dirbase & 0xFFFFF000) | (((address >> 22) & 0x3FF) << 2).
   b. dir := bus.longRead(dirAddr XOR 4) (page tables are little-endian longs on
      the MSB-first bus, independent of BE).
   c. dir.P == 0 → fault (DAT/IAT by `data`). Protection(dir) fault → fault.
   d. Accessed bit: if dir.A == 0: if interlocked → fault (DAT/IAT by `data`), stop;
      else set A and write the entry back with bus.writeLong(entry, dirAddr XOR 4).
   e. pteAddr := (dir & 0xFFFFF000) | (((address >> 12) & 0x3FF) << 2); pte read the
      same way.
   f. pte.P == 0 → fault. Protection(pte) → fault. A-bit handling as (d).
   g. If write and pte.D == 0 → DAT fault. (Directory D is never tested.)
   h. flags := (dir & pte & (P|U|W)) | (pte & (WT|CD|D)). frame := pte & 0xFFFFF000.
   i. Forget both recent-page entries; insert {page, flags, frame} into the TLB.
   j. Return frame | (address & 0xFFF).
WT and CD are carried but have no effect.

### 8.3 Data address (MemoryAccess.swift) — dataAddress(address, write, size)
Returns physical address or "faulted".
1. **Breakpoint**: enable = psr BW for write, BR for read. If enabled and
   (address & ~(size−1)) == (db & ~(size−1)) → DAT fault, return faulted.
2. **Alignment**: if address & (size−1) ≠ 0 → DAT fault, return faulted.
3. From here on, on **every** return path, perform *complete-interlock* (§9.2).
4. If ATE clear → return address unchanged.
5. key := (address & 0xFFFFF000) | (psr.U ? 1 : 0) | (epsr.WP ? 2 : 0).
6. If no trap is pending and key equals the recent entry for this access kind
   (lastWritten for writes, lastRead for reads), return recent.frame | offset.
7. physical := translate(address, data=true, write).
8. If a trap is pending and psr has IAT or DAT → return faulted.
9. If no trap pending, store {key, frame} into the recent entry for this kind.
10. Return physical.
`RecentPage` empty key = all ones (cannot match a real key).

### 8.4 TLB (TranslationCache.swift) — **[Policy]**
64 direct-mapped entries {page tag (all-ones = empty), frame, flags}.
slot(page) = (page XOR (page >> 6)) & 63. Lookup hits only if tag == page. Insert
overwrites the slot. Emptied by reset and ITI. Shared by instruction and data
accesses. Not keyed by U/WP (protection is re-checked from flags on each hit).

### 8.5 Wide-operand word placement
For 64- and 128-bit operands the k-th 32-bit word (k = 0 lowest) lives at bus address
physical + ((k XOR 1) × 4), accessed with longRead/writeLong directly — **no**
byte-order adjustment, in either BE mode.

### 8.6 Byte-order lane swizzle (8-, 16-, 32-bit data)
If BE set: bus address = physical. If BE clear (little-endian, reset default): bus
address = physical XOR 7 (byte), XOR 6 (16-bit), XOR 4 (32-bit). The value is passed
through unchanged otherwise.

**[Board-adapter convention; physical wiring unresolved]** §8.5, §8.6, the fetch of
§7.2 and the table reads of §8.2 at XOR 4 describe this emulator's MSB-first bus
contract. They are not established physical NeXTdimension wiring facts by virtue of
appearing in this specification or MacXT's `CLEANROOM_II.md` §4.13. Round-trip tests
and guest boots validate compatibility in the tested setup, not an independent
electrical derivation. See `Independent-evidence-review.md`, I3, for the processor
CS8 requirement and the remaining board-evidence gap.

---

## Part 9 — Core-unit instructions

### 9.1 Integer, logical, shift (IntegerInstructions.swift)
* leftOperand = (bit 26 set) ? sign-extended immediate : r[src1]. rightOperand = r[src2].
* Logical constants: *low* = opword & 0xFFFF (zero-extended); *high* = low << 16.
* **Logical** (and / andnot / or / xor and h-forms): andnot computes (NOT a) AND rightOperand
  where a = r[src1], low, or high. CC := (result == 0) via setCC; r[dest] := result.
  OF untouched. Opcodes 32, 36, 3A, 3E (high form + register) are unrecognised.
* **addu**: (sum, carry) = leftOperand + rightOperand (32-bit). CC := carry; OF := carry;
  r[dest] := sum.
* **subu**: CC := rightOperand ≤ leftOperand (unsigned); OF := rightOperand > leftOperand (unsigned);
  r[dest] := leftOperand − rightOperand.
* **adds**: OF := signed 32-bit overflow of leftOperand + rightOperand; CC := rightOperand < −leftOperand
  evaluated in 64-bit signed; r[dest] := sum (wrapping).
* **subs**: OF := signed overflow of leftOperand − rightOperand; CC := rightOperand > leftOperand (signed);
  r[dest] := leftOperand − rightOperand.
* **shl**: r[dest] := rightOperand << (leftOperand & 31).
* **shr**: r[dest] := rightOperand >>logical (leftOperand & 31); psr SC := leftOperand & 31.
* **shra**: r[dest] := rightOperand >>arithmetic (leftOperand & 31).
* **shrd** (register form only): n := psr SC. If n == 0 result := rightOperand; else result
  := (r[src1] << (32−n)) | (rightOperand >> n). r[dest] := result. No flags.
All shift counts are taken modulo 32 (shift by 32 = shift by 0).

### 9.2 Interlock (lock/unlock) and watchdog (Traps.swift)
* **lock**: if state ≠ none, ignore. Else set dirbase BL, state := locked, age := 0.
* **unlock**: if state ≠ locked, ignore. Else clear BL, state := unlocked.
* **complete-interlock** (called from §8.3 step 3): if state == unlocked → none.
* **watchdog** (end of every cycle): if interlocked: age += 1; if age > 33: set psr IT
  and take trap with saved pc = pc.
* While interlocked: interrupts are not taken (§6.6) and a needed A-bit update faults
  (§8.2d).

### 9.3 Condition-code writers
Core instructions write CC through setCC (suppressed while dimCCValid, §4). FP compares write it directly (§10.5).

### 9.4 Taking a trap (trapReturnPC)
1. fir := trapInDelaySlot ? delaySlotPC : trapReturnPC. trapAddressUnread := true.
2. PU := U; PIM := IM; U := 0; IM := 0.
3. DIM := (dim ≠ none).
4. DS := (dim == none ∧ dualRequested) ∨ (dim == temp ∧ ¬dualRequested).
5. Release bus lock: if interlocked or BL set → clear BL, set epsr IL, state := none.
6. dimCC := false; dimCCValid := false; pc := 0xFFFF_FF00.
Trap-type bits are set by whoever raised the trap. Note: the dual-mode latches
(dualEnabled/dualContinues/dualRequested) are **not** modified here; the end-of-cycle
boundary step then runs normally.

### 9.5 Unrecognised instruction / `trap`
Set psr IT, set trapPending.

### 9.6 Branches (ControlTransfers.swift)
Targets: *long* = pc + 4 + (long offset × 4); *short* = pc + 4 + (split immediate ×
4) — both with pc = the branch's own address.
* **br / call**: origin := pc; target := long; run delay slot (§6.7). If a trap is
  pending → set trapInDelaySlot, return. If call: r1 := origin + shadowLength
  (evaluated after the delay slot). pc := target; redirected.
* **bc / bnc** (no delay slot): cond := dimCCValid ? dimCC : psr CC. bc branches when
  cond is true, bnc when false: pc := long target, else pc := pc + 4. redirected.
* **bc.t / bnc.t**: uses psr CC directly (not dimCC). If CC ≠ wanted: pc := pc +
  shadowLength (skips the next instruction/pair), redirected. Else run delay slot;
  trap → trapInDelaySlot, return; pc := long target; redirected.
* **bte / btne**: value = r[src1] (opcodes 14,16) or the zero-extended 5-bit src1
  field (15,17); equal := value == r[src2]; bte branches when equal, btne when not
  equal: pc := short target else pc + 4. redirected. No delay slot.

### 9.7 bri
origin := pc; entryPSR := psr; target := r[src1] (read before the delay slot).
Clear psr trap-type bits. If dim ≠ none and a trap is pending → return. Run delay
slot; trap → trapInDelaySlot, return. If entryPSR had any trap-type bit: U := PU,
IM := PIM, then *return-from-trap*: dim := DIM ? full : none; dualRequested := (DIM ≠
DS); trapAddressUnread := false. pc := target; redirected.

### 9.8 bla
origin := pc; target := short; step := r[src1]; counter := r[src2];
nextLCC := signed64(counter) ≥ −signed64(step). r[src2] := step + counter.
Run delay slot; trap → trapInDelaySlot, return. If psr LCC (the *old* value): pc :=
target, else pc := pc + shadowLength. Then LCC := nextLCC. redirected.

### 9.9 Core escape (opcode 0x13), selector = opword & 0x1F
1 lock; 7 unlock; 2 calli; 4 intovr (if epsr OF set → IT trap); all other values →
IT trap.
**calli**: origin := pc; target := r[src1]; r1 := pc + shadowLength (before the
delay slot); run delay slot; if trap pending → r1 := target, trapInDelaySlot, return;
pc := target; redirected.

---

## Part 10 — Floating-point unit

### 10.1 FP sub-decoder (FloatingPoint.swift), opcode 0x12
First, *report owed result exception* (§10.3, unconditional form); if it trapped, stop.
Then dispatch on op = opword & 0x7F:

| op | Instruction | § |
|---|---|---|
| 00–1F | dual operations pfam/pfsm/pfmam/pfmsm | 10.7 |
| 20 | fmul / pfmul | 10.6 |
| 24 | pfmul3.dd | 10.6 |
| 21 | fmlow.dd | 10.6 |
| 22 / 23 | frcp / frsqr | 10.6 |
| 30 / 31 | fadd / fsub (+p) | 10.5 |
| 32 / 3A | fix / ftrunc (+p) | 10.5 |
| 33 | famov (+p) | 10.5 |
| 34 | pfgt (R=0) / pfle (R=1) | 10.5 |
| 35 | pfeq | 10.5 |
| 40 | fxfr | 10.8 |
| 49 / 4D | fiadd / fisub (+p) | 10.8 |
| 50 / 51 | faddp / faddz | 10.8 |
| 57 / 5F | fzchkl / fzchks | 10.8 |
| 5A | form | 10.8 |
| other | unrecognised → IT trap | 9.5 |

Helpers: sourceDouble = S bit; resultDouble = R bit; pipelined = P bit;
*stage(double, d, s)* builds a fresh stage set double(d bits) or set single(s bits).
*setF(i, stage)*: setFPair if stage.double else setFS (low 32).

### 10.2 Rounding (Rounding.swift)
RM from fsr bits 3..2. Host arithmetic is IEEE round-to-nearest-even; other modes are
derived:
* *directed(nearest, errSign, mode)*: if nearest not finite or errSign == 0 → nearest.
  mode 1 (down): errSign < 0 → nextDown. mode 2 (up): errSign > 0 → nextUp. mode 3
  (chop): if nearest > 0 behave as down, else as up.
* *arithmetic(a, b, op, mode)* (in the operand type, Float or Double):
  add/sub: s = a + b' (b' = ±b); if mode ≠ 0 and s finite, error by two-sum:
  part = s − a; err = (a − (s − part)) + (b' − part); directed(s, sign(err)).
  multiply: p = a·b; err = fma(a, b, −p); directed. divide: q = a/b; if mode ≠ 0,
  q finite, b finite: rem = fma(−q, b, a); errSign = sign(rem)·sign(b); directed.
* *narrow(double, mode)*: n = Float(value) (nearest); if mode ≠ 0 and n finite:
  directed(n, sign(value − Double(n))).
* *integer(value, rule)*: NaN → 0x7FFFFFFF; r = value rounded by rule;
  r ≥ 2³¹ → 0x7FFFFFFF; r < −2³¹ → 0x80000000; else two's complement of r.
* rule from RM: 0 nearest-even, 1 down, 2 up, 3 toward zero.

### 10.3 Exceptions (FloatingPointExceptions.swift)

**Invalid operand** (bits, double): exponent all ones (Inf/NaN) → invalid; exponent 0
with non-zero fraction (denormal) → invalid; zero and normals valid.

**Source-exception check** (opword, reads1, reads2): precision = S bit. invalid :=
(reads1 ∧ invalid(f src1)) ∨ (reads2 ∧ invalid(f src2)). Then *raise(invalid)*:
fsr SE := invalid; if invalid ∧ FTE: set psr FT, trapPending, return "taken" (the
instruction is abandoned, no register/pipeline change). Otherwise continue.
**[Policy]** with FTE clear, invalid operands are computed in host IEEE arithmetic.

**isExact(a, b, op, result)** (in Double): result not finite → false. add/sub:
part = result − a; residual = (a − (result − part)) + (b' − part); exact iff 0.
multiply: exact iff fma(a, b, −result) == 0. divide: exact iff fma(−result, b, a) == 0.

**status(of result in its delivered precision, wanted: Double, exact)**:
overflow := result is infinite; else underflow := wanted ≠ 0 ∧ |result| < smallest
normal of the delivered precision; inexact := ¬exact ∨ overflow ∨ underflow.

**note adder / multiplier (status, register, wide)**: only when the status is not
clean: store it as the pending status for that unit and set resultRegister := register,
resultIsWide := wide (shared by both units). Clean statuses do not clear an existing
pending one. Statuses are only computed while FTE is set ("watching results").

**reportable(status)**: overflow; or underflow with fsr FZ clear; or inexact with fsr
TI set.

**restored status decode(bits, adder)**: overflow/underflow/inexact from AO/AU/AI
(adder) or MO/MU/MI (multiplier) bits of a stage's restoredStatus (nil = 0).

**Report owed result exception — unconditional form** (called by every FP-escape
instruction, fst, pst.d):
1. rA := decode(A2.restoredStatus, adder); rM := decode(multiplier last stage's
   restoredStatus, multiplier) where last stage = M2 if (depth, or 3 if depth 0) == 3
   else M1. restoredReport := reportable(rA) ∨ reportable(rM).
2. adder := pending adder OR rA (field-wise); multiplier := pending mult OR rM.
3. If both clean → return false (nothing cleared).
4. owed := reportable(adder) ∨ reportable(multiplier). If ¬owed or FTE clear: clear
   both pending statuses; return false.
5. fsr: clear AO AU AI MO MU MI and RR; set those from the merged statuses; RR :=
   restoredReport ? 0 : resultRegister (bits 21..17).
6. Clear both pending statuses; set psr FT; trapPending; return true (the instruction
   does nothing else).

**Overlap form** (fld, pfld, ixfr; destination register range D): if both pending
statuses clean → false (restored statuses not considered here). If D does not
overlap [resultRegister, resultRegister + (resultIsWide ? 2 : 1)) → false. Else run
the unconditional form.

### 10.4 Pipelines (FloatingPointPipelines.swift)
* *Multiplier output(stages)*: depth := multiplierDepth if ≠ 0 else stages; output =
  M2 if depth == 3 else M1.
* *Push adder(result)*: A2 := A1; A1 := A0; A0.load(result).
* *Push multiplier(result, stages)*: if stages == 3: M2 := (multiplierDepth == 2 ?
  empty stage : M1). Then M1 := M0; M0.load(result); multiplierDepth := stages.
* *Publish restored status(stage, adder)*: if stage.restoredStatus present: fsr bits
  under the unit mask (adder 0x01C1E000, mult 0x00001E00) := those bits of it; if AI
  (adder) / MI (mult) bit is set in it, set fsr bit 7.
* *Advance adder(result)*: fsr ARP := A1.double (before shift); push; publish(A2).
* *Advance multiplier(result, stages)*: push; last := output(stages); MRP :=
  last.double; publish(last).
* *Scalar adder(result)*: A0 := empty; A1 := empty; A2 := result.
* *Scalar multiplier(result, stages)*: depth := stages; M0 := empty; if stages == 3:
  M1 := empty, M2 := result; else M1 := result, M2 := empty.
* *Scalar graphics(result)*: G := result.
* *Graphics(opword, result64)*: if not pipelined: setFPair(dest, result); G := double
  stage(result). Pipelined: setF(dest, G); G.set double(result).

### 10.5 Adder instructions (FloatingPointAdder.swift)
**fadd/fsub** (op 30/31; subtract = bit 0):
1. Source check reads1 & reads2.
2. bypass := P ∧ dest ≠ 0. For each source equal to dest under bypass, read A2's
   contents (double or single per S) instead of the register.
3. S=1: wide := arithmetic(double); if R=0 single := narrow(wide). S=0: if R=1 wide :=
   arithmetic on the values widened to double, else single := Float arithmetic.
4. If FTE: compute using the **registers** (not the bypassed values) as Doubles:
   wanted := l ± r; rounded := R ? wide : Double(single); exact := isExact(l, r, op,
   rounded); status via §10.3 in the result precision; note adder(dest, wide = R).
5. result := stage(R, wide, single). Not P: setF(dest, result); scalar adder(result).
   P: setF(dest, A2); advance adder(result).

**famov** (33): source check src1 only. S=1: wide := f double; if R=0 single :=
narrow(wide). S=0: single := f single; if R=1 wide := exact widening. No status.
Pipeline handling as fadd step 5.

**fix / ftrunc** (32 / 3A, truncate = bit 3): source check src1. rule := toward zero
for ftrunc else RM. value := source in S precision (as Double). integer := §10.2. If
FTE: overflow := integer ∈ {0x7FFFFFFF, 0x80000000}; note adder(dest, wide = true).
Result is always a **double** stage whose value is the integer zero-extended to 64
bits (R ignored). Pipeline handling as fadd step 5.

**pfgt / pfle / pfeq** (34 / 35): source check both.
dimCC := current psr CC; dimCCValid := (dim ≠ none).
c := opword & 0x81: 0x00 → CC := a > b; 0x80 → CC := ¬(a ≤ b); otherwise (0x01/0x81)
→ CC := a == b. Comparison in S precision (IEEE semantics; NaN compares false).
Writes psr CC **directly** (not via setCC). Then setF(dest, A2); advance adder with a
zero stage in S precision. No result status. (Executed as pipelined regardless of P.)

### 10.6 Multiplier instructions (FloatingPointMultiplier.swift)
**fmul / pfmul / pfmul3.dd** (20 / 24):
1. Source check both.
2. stages := (S ∧ opword bit 2 == 0) ? 2 : 3. last := multiplier output(stages)
   (computed *before* advancing). bypass := P ∧ dest ≠ 0 ∧ src2 == dest (src1 is never
   bypassed) → src2 reads `last`'s contents.
3. Arithmetic as fadd step 3 with multiply.
4. If FTE: status from registers as fadd step 4 (wanted := l·r); note multiplier.
5. Not P: setF(dest, result); scalar multiplier(result, stages). P: setF(dest, last);
   advance multiplier(result, stages).

**fmlow.dd** (21): no source check, no status, no pipeline effect (P ignored).
sigA := (fPair(src1) & 0x000FFFFFFFFFFFFF) | 2⁵²; sigB likewise from src2. 128-bit
product. result := (product low 64 & 0x001FFFFFFFFFFFFF) | (bit 105 of product << 53).
setFPair(dest, result).

**frcp / frsqr** (22 / 23): source check src2 only. Then:
* S=1: bits := fPair(src2). If (bits & ~sign) == 0, or (frsqr and sign set): raise source
  exception (SE set; FT trap if FTE) and **return without writing**, whether or not FTE
  is set. x := double(bits); d := frsqr ? √x : x; q := arithmetic(1, d, divide, RM).
  R=1: setFPair(dest, q); R=0: setFS(dest, narrow(q)).
* S=0: same with single: zero/negative test on 0x7FFFFFFF / bit 31;
  R=1: setFPair(dest, Double(q)); else setFS(dest, q).
No pipeline effect, no result status. **[Policy]** host division, preceded by a separately
rounded host square root for `frsqr`, rather than the chip's table. The earlier description
as a correctly rounded reciprocal square root was not established: composing two rounded
operations is not a single-rounding proof. Intel §6.3.3 (240329-003, p. 6-9) specifies an
absolute mantissa error under 2^-7. `NumericEvidenceTests` checks finite samples only;
it does not prove that bound across all inputs, range boundaries, or precision conversions.

### 10.7 Dual operations (DualOperations.swift), op 00–1F
Fields: route r := opword & 0xF; subtract := opword bit 4; P selects feedback.
stagesM := S ? 2 : 3. Let **M** = multiplier output(stagesM) (full 64-bit value),
**A** = A2 value, **F** = P ? A : M.

**Operand routing** (M1×M2 into multiplier; A1 ± A2 into adder):

| r | M1 | M2 | A1 | A2 | T loaded | K loaded |
|---|---|---|---|---|---|---|
| 0 | KR | src2 | src1 | M | – | – |
| 1 | KR | src2 | T | M | – | KR ← src1 |
| 2 | KR | src2 | src1 | F | T | – |
| 3 | KR | src2 | T | F | T | KR ← src1 |
| 4 | KI | src2 | src1 | M | – | – |
| 5 | KI | src2 | T | M | – | KI ← src1 |
| 6 | KI | src2 | src1 | F | T | – |
| 7 | KI | src2 | T | F | T | KI ← src1 |
| 8 | KR | F | src1 | src2 | T | – |
| 9 | src1 | src2 | F | M | – | – |
| 10 | KR | F | src1 | src2 | – | – |
| 11 | src1 | src2 | T | F | T | – |
| 12 | KI | F | src1 | src2 | T | – |
| 13 | src1 | src2 | T | M | – | – |
| 14 | KI | F | src1 | src2 | – | – |
| 15 | src1 | src2 | T | F | – | – |

**Operand values**: multiplier operands at S width, adder operands at R width.
src1/src2 = fPair(reg) (single uses low 32 bits). KR/KI/T in single width are unpacked
from the special format: sign = bit 63 → bit 31, bits 31..0 low 31 := (value >> 29) &
0x7FFFFFFF; at double width raw. M/F/A are raw stage values (single uses low 32).
All four inputs are read **before** any write (so K-loads and T-loads affect the
*next* instruction, not this one).

**Bypass**: if dest ≠ 0, output := P ? A2 : (multiplier output stage). If M2 is src2
and src2 == dest → M2 := output contents at S width. If A1 is src1 and src1 == dest →
output contents at R width. If A2 is src2 and src2 == dest → likewise.

**Steps**:
1. invalid := any of the four inputs invalid (multiplier ones at S precision, adder
   ones at R precision). raise(invalid); if taken, stop (no writes).
2. product: S=1 → double multiply, result as stage(R, wide, R ? – : narrow(wide));
   S=0 → R=1 double multiply of widened singles else Float multiply.
3. sum: R=1 double add/sub of A1, A2; else Float add/sub of their low 32 bits.
4. T-load (column above): T := M.double ? M.value : special(M low 32).
   special(s) := (s & 0x80000000) << 32 | (s & 0x7FFFFFFF) << 29 (exponent not
   re-biased; bits 62..60 zero).
5. K-load: value := S ? fPair(src1) : special(f[src1]) into KR or KI.
6. If FTE: multiplier status := status(product in R precision, wanted = same value,
   exact = true) → note multiplier(dest, R); adder status likewise from sum → note
   adder(dest, R). (Only overflow/underflow can arise, inexact only alongside them.)
7. setF(dest, output); advance multiplier(product, stagesM); advance adder(sum).

### 10.8 Graphics instructions (GraphicsInstructions.swift)
No source-exception checks.
* **fxfr** (40): r[dest] := f[src1]; G := empty stage.
* **fiadd / fisub** (49 / 4D, subtract = bit 2): S=1: 64-bit wrapping fPair(src1) ±
  fPair(src2) as double stage; S=0: 32-bit wrapping as single stage. Not P: setF(dest,
  result); G := result. P: fsr IRP := R bit; setF(dest, G); G.load(result).
* *fieldAdd(a, b, width 16|32)*: lane-wise add with no carry between lanes:
  H := 0x8000800080008000 (16) or 0x8000000080000000 (32);
  ((a & ~H) + (b & ~H)) XOR ((a XOR b) & H).
* **faddp** (50): PS := psr bits 23..22. sum := fieldAdd(fPair(src1), fPair(src2), PS==2 ?
  32 : 16). MERGE := ((MERGE >> s) & ~mask) | (sum & mask) with (s, mask) =
  PS0: (8, 0xFF00FF00FF00FF00); PS1: (6, 0xFC00FC00FC00FC00); PS2: (8,
  0xFF000000FF000000); PS3: MERGE unchanged. Then Graphics(opword, sum).
* **faddz** (51): sum := fieldAdd(..., 32); MERGE := ((MERGE >> 16) &
  ~0xFFFF0000FFFF0000) | (sum & 0xFFFF0000FFFF0000); Graphics(opword, sum).
* **fzchks** (5F, 16-bit) / **fzchkl** (57, 32-bit): a := fPair(src1), b := fPair(src2),
  pm := psr PM. 16-bit: pm := (pm >> 4) & 0xF; for each 16-bit field i = 3..0:
  result field i := min(aᵢ, bᵢ) unsigned; if bᵢ ≤ aᵢ set pm bit (4 + i). 32-bit: pm :=
  (pm >> 2) & 0x3F; fields i = 1..0: min; if bᵢ ≤ aᵢ set pm bit (6 + i). psr PM := pm
  & 0xFF. MERGE := 0. Graphics(opword, result).
* **form** (5A): result := fPair(src1) | MERGE; MERGE := 0; Graphics(opword, result).

---

## Part 11 — Memory and control-register instructions

### 11.1 ld.b / ld.s / ld.l (MemoryInstructions.swift)
size := (opword bit 28 == 0) ? 1 : (bit 0 ? 4 : 2). base := r[src2]. offset := bit 26 ?
(immediate, with bit 0 cleared if bit 28 set) : r[src1]. address := offset + base.
dataAddress(read, size); on fault stop (no register change). Read 8/16/32 via the
lane swizzle (§8.6); bytes and shorts are sign-extended. r[dest] := value.

### 11.2 st.b / st.s / st.l
size as 11.1. offset := split immediate (bit 0 cleared if bit 28 set). address :=
offset + r[src2]. value := r[src1]. dataAddress(write, size); on fault stop. Write
low 8/16/32 bits via lane swizzle.

### 11.3 ixfr (02)
Overlap-form result report on range [dest, dest+1); if taken stop. setFS(dest,
r[src1]).

### 11.4 fld / pfld (08,09 / 18,19; pfld ⇔ opword bit 30)
size code = bits 2..1: 0 → 8 bytes, 2 → 16 bytes, 1 or 3 → 4 bytes.
*wide offset(imm)*: if opword bit 1 set → imm & ~3 else imm & ~7.
address := (bit 26 ? wideOffset(immediate) : r[src1]) + r[src2].
1. Overlap-form report on [dest, dest + size/4); if taken stop.
2. If bit 0 (auto-increment): r[src2] := address (before the access; stands even if
   the access faults).
3. dataAddress(read, size); on fault stop.
4. **fld**: size 4 → f[dest] := 32-bit swizzled read. size 8/16 → word k of the
   operand (§8.5) into f[dest+k], for k < size/4 while dest + k ≤ 31 (words beyond f31
   discarded). Afterwards, if dest < 2, f0 and f1 are forced back to 0.
5. **pfld**: arriving stage := size 8 ? double(word1 << 32 | word0, §8.5) : single(32-
   bit swizzled read). (A size-16 pfld therefore loads one 32-bit value after 16-byte
   alignment/breakpoint checks.) fsr LRP := L1.double. Write L2 to dest (setFPair if L2
   double else setFS). L2 := L1; L1 := L0; L0.load(arriving).

### 11.5 fst (0A,0B)
1. Unconditional-form report; if taken stop.
2. size/address as 11.4; source register = dest field. Auto-increment as 11.4.
3. dataAddress(write, size); on fault stop.
4. size 4 → 32-bit swizzled write of f[src]. size 8/16 → word k (§8.5) := f[src+k] if
   src+k ≤ 31 else 0.

### 11.6 pst.d (0F)
1. Unconditional-form report; if taken stop.
2. address := wideOffset(immediate) + r[src2] (bit 26 not consulted). If bit 0:
   r[src2] := address.
3. From psr: PS, PM (8 bits). Compute byte-enable mask E (bit i = operand byte i, 0 =
   least significant) and new PM:
   * PS 0: E := PM; newPM := 0.
   * PS 1: each of PM bits 0..3 enables bytes 2i and 2i+1; newPM := (PM >> 4) & 0xF.
   * PS 2: PM bit 0 → E 0x0F, bit 1 → E 0xF0; newPM := (PM >> 2) & 0x3F.
   * PS 3: E := 0xFF; PM unchanged.
   psr PM := newPM — **before** the access check, so PM shifts even on a fault.
4. dataAddress(write, size 8); on fault stop.
5. If E == 0 stop. v := fPair(src). If E == 0xFF: word0 := low 32, word1 := high 32
   written per §8.5. Else for each set bit i: writeByte(byte i of v, physical + (7 −
   i)) — no lane swizzle.

### 11.7 flush (0D)
If psr U set → no effect. If bit 0 clear → no effect. Else r[src2] := wideOffset(
immediate) + r[src2]. No memory access, no alignment or breakpoint check, no
interlock completion (no data cache modelled).

### 11.8 ld.c (0C) (ControlInstructions.swift)
reg := bits 23..21. If reg ≥ 6 → r[dest] := 0. If reg == 0 (fir): if
trapAddressUnread is false, fir := (dim ≠ none ? pc − 4 : pc) where pc is the ld.c's
address; then trapAddressUnread := false. r[dest] := control[reg].

### 11.9 st.c (0E)
reg := bits 23..21; value := r[src1]; user := psr U.
* psr: user → psr := (value & ~0xFFF3) | (psr & 0xFFF3); supervisor → psr := value.
* dirbase: ignored in user mode. If value has ITI: invalidate pairCache and TLB (incl.
  recent pages) and clear ITI from value. dirbase := value.
* db: ignored in user mode; else db := value.
* fsr (allowed in both modes): if value bit 4 (U): A0.restoredStatus := value &
  0x01C1E000; M0.restoredStatus := value & 0x00001E00. fsr := ((value & 0x003E01EF) |
  (fsr & ~0x003E01EF)) with bit 4 cleared.
* epsr: ignored in user mode; else epsr := (value & ~0x003E1FFF) | (epsr &
  0x003E1FFF).
* fir, 6, 7: ignored.

---

## Part 12 — (none)

The package has no disassembler; this part described one and is kept only so the
later parts keep their numbers.

---

## Part 13 — Test harness contract (Tests/Support.swift)

To run the existing tests black-box against a clean-room build, the build must expose
the same API (§2) plus the internal names the tests reach via `@testable import`
(the tests use internal state; a clean-room build should either provide equivalents or
the test oracle team should adapt the tests). The harness defines:
* `TestBus`: 1 MiB RAM mirrored through the address space (address & 0xFFFFF),
  MSB-first words/longs composed from bytes; 256-byte boot ROM (address & 0xFF);
  settable `interruptRequest`, `needsAttention`; a byte-write counter.
  `load(program, at:)` writes each instruction word w_i at ((at + 4i) XOR 4);
  `writeLittleLong/readLittleLong` use address XOR 4 (page tables).
* `machine(program, bigEndian:)`: reset, dirbase := 0 (leave CS8), optional BE,
  pc := 0x1000, r1..r31 := 0, program at 0x1000.
* `step(cpu, bus, n)`: cycle until `executed` has advanced by n.
* `Asm`: encoders for the formats (REG: opcode<<26 | src2<<21 | dest<<16 | src1<<11;
  immediate in bits 15..0; split constant; CTRL 26-bit offset; FP flags P 0x400, D
  0x200, S 0x100, R 0x080).

---

## Part 14 — Known inconsistencies in comments and docs (for the record)

These are statements in comments or docs that do not match the code. The
**code behaviour** is what this specification describes.
1. `Core.swift` lines 20-23 say misaligned-operand and data-breakpoint faults are not
   implemented; `MemoryAccess.swift` implements both (§8.3).
2. `FloatingPoint.swift` line 13 and `FloatingPointAdder.swift` lines 106-109 say no
   result exceptions are raised; `FloatingPointExceptions.swift` implements them
   (§10.3) and fix/ftrunc do record overflow.
3. Several `Documentation/*.md` files reference file names that no longer exist
   (§1.3).
4. `Core.swift` line 15-16 says lock/unlock do not set BL; `Traps.swift` does set and
   clear dirbase BL.
5. Result status for fadd/fmul is computed from register operands even when a
   pipelined bypass substituted the last-stage value (§10.5 step 4) — reproduce if
   bit-compatibility with this package is the goal.

## Part 15 — Explicitly not modelled
Data cache (flush and WT/CD have no effect); timing (one cycle = one instruction or one
aligned pair); per-stage result status beyond the restoredStatus mechanism; N11-only
registers (control numbers 6, 7 read 0); LOCK# pin.
