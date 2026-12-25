# The i860 XP (N11) model

The processor can run as an i860 XR (N10) (the default, the NeXTdimension's part) or as an
i860 XP (N11). The host picks one when it makes the processor:

```swift
var cpu = i860Xp(model: .n11)   // or i860Xp() for the N10
cpu.reset()                    // keeps the model
cpu.reset(model: .n10)          // switches model as part of RESET
```

`cpu.model` reports the model in use. Everything in this file applies only when the model
is `.n11` (N11, the i860 XP). With `.n10` (N10, the i860 XR) the processor behaves exactly as before.

## Sources

* **Intel, *i860 XP (N11) Microprocessor Data Book*, order 240874-001, May 1991.** All behaviour
  in this file comes from it. Section numbers below are the data book's.
  Instruction encodings are in its Table 10.5 and Figure 10.2.

The data book's register figures (2.5 epsr, 2.7 fsr, 2.13 page-table entries) are badly
scanned. Their bit positions were read from the figure's label order, then checked by
OCR of the rendered pages and against the N10 positions the figures share.

## Model-dependent state

| Item | N10 | N11 |
|---|---|---|
| epsr after RESET | `0x0004_0701` (type 1, stepping 7 (D0), DCS 1) | type **2** (bits 7..0), stepping 0, DCS **2** (bits 21..18, 16 KB), **PEF** (bit 15) and **BEF** (bit 16) set (Table 2.11, "Register and Cache Values after Reset") |
| Control-register selector in `ld.c`/`st.c` | bits 23..21; 6 and 7 read 0 | bits 24..21; 6 bear, 7 ccr, 8–11 p0–p3; 12–15 read 0 and ignore writes |
| Instruction cache | 4 KB: 256 sets × 2 pair lines, LRU, inline | 16 KB: 128 sets × 4 ways of 32-byte lines (§3.2.2, Figure 3.5), on the heap (copy-on-write), created on the first fill. A miss fills the line; a physical line is held once. Code from a page with CD set is not cached (§3.2); KEN# is not asked for code, so boards keep their code cached. Replacement as §3.2.3: first invalid way, then a counter; RC 01 fills way RB |
| Data cache | 8 KB: 128 sets × 2 ways, write-back, no CD or WT pages, `pfld` and locks read a hit, `flush` replaces way RB (XR manual §4.3, §5.13) | 16 KB: 128 sets × 4 ways, MESI, below |
| TLB (4 KB pages) | 64 entries, direct-mapped (package policy) | 64 entries, 16 sets × 4 ways (§3.1). Same replacement; RC 01 fills way RB |
| TLB (4 MB pages) | none (no 4 MB pages) | separate, 16 entries, 4 sets × 4 ways (§3.1, Figure 3.2), tagged by address bits 31..22. Both TLBs are looked up for every translation. Same replacement and RC 01 rule; ITI and RESET empty it |
| epsr bits `st.c` cannot change | `0x003E_1FFF` | that plus **SO** (bit 30) |

### epsr bits added by the N11 (§2.2.4)

PEF 15, BEF 16, BS 25, DI 26, AI 27, PT 28, PI 29, SO 30. The bits shared with the N10
are unchanged: IL 13, WP 14, INT 17, DCS 21..18, PBM 22, BE 23 and OF 24.

### Extra control registers (§2.2.10–2.2.12)

* **bear** (6): read-only. Loaded with bits 31..3 of a failed cycle's bus address by a
  bus or parity error trap (below); reading it with `ld.c` re-arms those traps.
* **ccr** (7): readable in either mode, writable only in supervisor mode. CO (bit 3) and
  DO (bit 2) both set map the detached CCU at CCUBASE (below).
* **p0–p3** (8–11): "do not affect processor operation". Readable in either mode,
  writable only in supervisor mode.

The host's `cpu[.bear]`, `cpu[.ccr]` and `cpu[.p0]`…`cpu[.p3]` give raw access, as
they do for the other registers.

### dirbase (§2.2.6, Figure 2.6)

* **DPS** (bits 3..1): stored and read back. It only tells the NENE# pin how many low
  address bits (12 + DPS) to ignore, and there is no NENE# pin here.
* **CS8** (bit 7): set by hardware at RESET (INT pin); `st.c` can clear it but never set it,
  on both models (XR manual page 3-7, data book §2.2.6).
* **LB** (bit 6, reserved on the N10): stored, and once set `st.c` cannot clear it; only
  RESET does ("the LB bit cannot be cleared except by resetting the processor"). Two-clock
  late back-off is bus timing, so nothing else changes. One-clock late back-off by pin
  strapping at RESET (which makes LB have no effect) is not modelled.

## New instructions (§10 instruction summary; core-escape encoding table in the instruction-format appendix)

These are core-escape (opcode 0x13) codes 8–11. Bits 10..9 give the operand size:
00 byte, 01 short, 10 long. 11 is reserved and raises an instruction trap.

| Code | Instruction | Effect |
|---|---|---|
| 8 | `ldio.x rightOperand,idest` | idest ← `bus.readIO(at:size:)` |
| 9 | `stio.x isrc1ni,rightOperand` | `bus.writeIO(leftOperand, at:size:)` |
| 10 | `ldint.x rightOperand,idest` | idest ← `bus.interruptAcknowledge(at:size:)` |
| 11 | `scyc.x rightOperand` | `bus.specialCycle(at:size:)` |

* "When at user level, privileged instructions (ldio, stio, scyc, ldint) have no effect."
* These accesses are not paged: the address is rightOperand as it stands.
* "Big endian mode affects … the ldio, stio, ldint and scyc instructions." With BE clear,
  the address handed to the bus has its low bits complemented (XOR 7 for a byte, 6 for a
  short, 4 for a long), the same lane rule data accesses use.
* A byte or short result is sign-extended to 32 bits, as `ld.x` does. **Assumption:**
  the data book shows only `idest ← port.x(rightOperand)`.
* Each one is a bus cycle, so it ends a lock sequence the way a load or store does (the
  data book's interrupt-acknowledge example unlocks "after the next ldint").
* On the N10 these codes are still unrecognised and raise an instruction trap.

`i860XpBus` gains the four methods. Their default implementations give an empty I/O
space: reads return 0, and writes and special cycles do nothing. Existing buses compile
unchanged.

## pfld.q (§10, pfld; §2.2.8 Table 2.6)

On the N11, `pfld` with size code 2 loads 16 bytes:
* Each load-pipe stage carries the extra upper 64 bits alongside it.
* When a quad leaves L2 it writes fdest through fdest+3. Registers past f31 are dropped,
  and f0/f1 stay zero.
* Every N11 `pfld` sets fsr **LRP1:LRP0** (bits 26:25) for the operand that is last once the pipeline has moved:
  01 for 4 bytes, 10 for 8, 11 for 16.

On the N10, `pfld.q` keeps its earlier behaviour.

## Pipeline-use trap (epsr PT, PI; §2.2.4)

The check covers every FP-escape (0x12) instruction and `pfld`:
* **PT set:** the instruction does not run. PI and psr IT are set and an instruction trap
  is taken.
* **PT clear:** PI is set by a `pfld` or by any pipelined instruction. That means the P
  bit is set, or the instruction is a dual operation, `pfmul3`, `pfgt`/`pfle` or `pfeq`.

## Trap markers DI and AI (§2.2.4)

At every trap entry the N11 rewrites both bits:
* **DI** is set when the trap is in a delay slot, and cleared otherwise.
* **AI** is set when the instruction that raised the trap autoincrements, in a delay slot
  too, or when a `bla`'s slot trapped, and cleared otherwise. Those instructions are `fld`, `fst`, `pfld`, `pst.d` and `flush` with bit 0
  set, and `bla`.

## 4 MB pages (§2.4.4, §2.4.5)

Bit 7 of a page-directory entry selects a 4 MB page. The N11 walk is:
1. Directory P, W and U checks, as on the N10.
2. For a write to a 4 MB page whose directory D bit is clear: data-access fault (step 6).
3. Accessed-bit handling, including the locked-sequence fault, as on the N10.
4. For a 4 MB page: physical = PDE bits 31..22 : address bits 21..0. P, U, W, WT, CD and D
   all come from the directory entry.
5. Otherwise the 4 KB walk continues as on the N10.

A 4 MB page's translation goes into the separate 4 MB TLB (table above). On the N10, bit 7 stays reserved and is ignored.

## Data cache (§3.2, §3.3, §10 flush)

16 KB, four ways of 128 sets of 32-byte lines, physically tagged, kept in memory order at
the bus address (BE has no influence). `Sources/DataCache.swift`.

* **What may be cached:** a line is filled only on a read miss, when the page's CD is clear,
  RC is not 11, and the board asserts KEN# (`i860XpBus.cacheable(at:)`). The default is no, so
  a board that does not say otherwise (MacXT today) caches nothing and behaves exactly as
  before. A board that says yes must snoop (`i860Xp.snoop`, below) when another master
  touches memory the XP may cache.
* **States:** fill E, or S on a WT page (WT makes the processor ignore WB/WT#; the pin is
  taken as always high). Store hit: E becomes M with no bus cycle, M stays, S writes through
  and stays S. Store miss: to the bus, nothing allocated.
* **Replacement:** first invalid way 0..3, else a two-bit counter that advances on each
  replacement of a valid line (the chip's counter is not specified; RESET and ITI zero it).
  RC 01/10 replace way RB; RC 11 is taken as "no fills". A modified victim is written back
  at its physical tag first.
* **Locked accesses:** loads use bus data unless the line is M; stores go to the bus and
  update a hit line. **pfld:** always the bus, never fills, but a hit on an M line supplies
  the cached data.
* **Cache state wins** over page attributes (§3.3.4): a hit serves a CD access, and a store
  to a WT page hitting E or M only updates the cache.
* **flush:** with RC 01/10, way RB of the set the address selects; otherwise the line holding
  the address (translated through the TLB when paging is on; no walk, no fault). Written
  back if modified, then invalidated. Suppressed in user mode, as on the N10.
* **Paging-unit writes** (setting A) are snooped by the cache for invalidation (§3.3.3).
  Page-table reads do not search the cache, as the book says.
* ITI invalidates only virtual tags, which this physically tagged model does not keep.

## Snooping (§3.3, Table 3.3, §4.2.19-4.2.20)

`cpu.snoop(at: busAddress, invalidate:, memory:) -> SnoopResult(hit:, modified:)` is the
inquiry cycle: a board calls it before another master reads (`invalidate: false`, INV = 0)
or writes (`invalidate: true`, INV = 1) memory the XP may cache. It covers the 32-byte
line holding the address.

* Data cache: a modified line is written back through `memory` first (HITM#). INV = 0
  leaves the line shared; INV = 1 invalidates it.
* Instruction cache: only S and I exist. INV = 1 drops every cached pair of the line. Lines
  are found by the bus address they were fetched from (each keeps its physical tag); the set
  index lies inside the page offset, so no reverse translation is needed.
* `hit` is HIT# (a valid line in either cache), `modified` is HITM#.
* The N10 has no snooping: the call does nothing and reports no hit.

Pins and their timing (EADS#, FLINE#, the hold windows) are not modelled; the inquiry and
any write-back happen inside the call. MacXT does not call it yet (another repository).

## Bus and parity errors (§2.2.4, §2.2.10, §2.8.6, §2.8.7, §4.2.5)

A board reports a failed cycle through `i860XpBus.takeBusFault() -> i860XpBusFault?`
(`.bus` for BERR, `.parity` for a read with PEN# active and bad parity, plus the cycle's bus
address); the default is nil, so the bus never fails unless the board says so. The N11 asks
at the end of each cycle that may have touched the bus; each fault is reported once.

* **Masked** while epsr BEF or PEF is set (both are set at RESET) or bear has not been read
  since RESET or the last such trap. A masked fault is dropped.
* **Otherwise:** BEF (bus) or PEF (parity) is set, BS is set if the processor was in
  supervisor mode and cleared if in user mode, bear gets the address with bits 2..0 clear,
  psr IN is set and the trap is taken. Neither psr IM nor a lock sequence holds it off.
* The trapped program is not restartable (the book's words); fir is the cycle-end pc.
* The N10 never asks.

Assumption: BS is written on every such trap (set or cleared); the book only says when it
is set.

## Detached CCU (family manual 240875-001 Chapter 6, §3.12-3.14; data book §2.5)

The behaviour comes from the *i860 Microprocessor Family Programmer's Reference Manual*
(240875-001, May 1991), Chapter 6. The XP data book defers to it. ccr's bit positions
(CO 3, DO 2, CCUBASE in the high bits with bit 12 zero) were read from Figure 2.8's field
separators and leader lines, because the scan's text lost the numbers.

* With ccr CO = DO = 1, `ld.x` and `st.x` to the first 4 KB page at CCUBASE (virtual
  address) reach the DCCU instead of memory: no bus cycle and no data cache. The second page
  stays ordinary memory. Other CO/DO values, and the N10, leave both pages as memory.
* Registers are named by address bits 11..3 (Table 6-1): cbr_0..15 `$000-$078`, cget
  `$F60`, cnewcurr `$FC0`, cstat `$FC8`, cstatci `$FD0`, cstatn `$FD8`, cclm `$FE8`,
  cver `$FF8`.
  * cbr_i loads give all ones; a store to cbr_0 clears NEWCURR and sets InLoop.
  * cget increments NEWCURR and returns it; cnewcurr reads and writes it.
  * cstat reads STAT (InLoop 0, Nested 1, Detached 2 = ccr DO); stores to cstat, cstatci and
    cstatn set InLoop and Nested from bits 0 and 1. A cstatci load clears InLoop when not
    nested; a cstatn load copies InLoop into Nested.
  * cver reads 0; cclm stores do nothing.
  * Other offsets read 0 and ignore stores. A store to cget and a load from cclm, which the
    manual leaves undefined, do nothing and read 0.
* The usual data-access traps (alignment, breakpoint, protection, not present) come first.

The access is translated so its traps are taken, but a TLB miss does not load the entry
(§6.3): the TLB is put back as it was. Departure: `ld.b` and `ld.s` extend the low bits of the value, a case
the manual leaves undefined.

## Native traces

`compilesTraces` works on the N11 too (TraceCompiler.swift). Its instruction cache is looked
up without reordering, every FP-escape word goes through the interpreter callback (so the
pipeline-use gate, epsr PT/PI, applies as usual), and the INT-pin poll after a bus cycle
takes a reported bus or parity error first, as `Stepper.pollInterruptPin` does.

## Not modelled

The data cache's virtual tags and timing, an external CCU, the bus and parity error pins and their timing (errors arrive as
`takeBusFault` reports), the
NENE# pin and late back-off timing behind DPS and LB, the chip's
exact pseudorandom replacement counter (a two-bit count here), the WB/WT# pin (taken as high), strong ordering, PCD/PWT pins, timing, and LOCK#
timing. The N11 note that "traps do not automatically deactivate LOCK#" concerns only
the pin. BL is still cleared at trap entry, because §2.2.6 says "Traps immediately
clear BL".
