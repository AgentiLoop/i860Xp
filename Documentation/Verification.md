# Verification: Appendix D, and fuzzing

The first four passes over this package each read a chapter against a file and
found something. The fifth found nothing to fix, which is itself worth writing
down — along with the two methods that produced that result, because both are
reusable.

## Appendix D, checked column by column

Appendix D is a table of every instruction with five columns: which unit
executes it, whether it is pipelined or a delayed branch, whether it sets CC,
which faults it can cause, and performance notes. It is a cross-check of almost
everything the other chapters say, in one place.

Read by geometry (the text layer interleaves its columns, as with the opcode
tables), it agrees with this package everywhere:

**Sets CC.** The table marks `adds`, `addu`, `and`, `andh`, `andnot`,
`andnoth`, `or`, `orh`, `subs`, `subu`, `xor`, `xorh`, and the three compares
`pfeq`, `pfgt`, `pfle`. Nothing else — not the shifts, not the loads and
stores, not the graphics instructions, not the branches. That is exactly the set
this core writes CC from.

**Delayed.** `bc.t`, `bnc.t`, `bla`, `br`, `bri`, `call` and `calli` carry the D
mark; `bc`, `bnc`, `bte` and `btne` do not. Which is the division this core
makes: a delay slot for the first group, none for the second, and for the two
`.t` forms a slot that runs only when the branch is taken.

**Faults.** DAT is marked on `fld.y`, `fst.y`, `ld.x`, `st.x`, `pst.d` and
`pfld.z` — the six instructions that reach `dataAddress` here — and on nothing
else. `flush` has no DAT, which is right: it addresses a cache block and this
core models no cache. IT is marked on `trap` and `intovr`. SE is marked on the
adder and multiplier instructions, and notably **not** on `fmlow`, which matches
section 6.3.2's "does not cause source- or result-exception traps".

**Units.** The graphics unit owns `faddp`, `faddz`, `fiadd`, `fisub`, `form`,
`fzchkl`, `fzchks` and `fxfr`; the adder owns `fadd`, `fsub`, `famov`, the
compares, and — the useful confirmation — **`pfix` and `pftrunc`, marked `A` and
`P`**. That is the bug cycle one fixed, stated independently in a table this
package had never read: the pipelined conversions are adder instructions.

The dual operations are marked `A&M`, the only entries that name two units.

## Fuzzing: what cannot be read out of a manual

Every thirty-two bit word is an instruction to the decoder — fifty-nine of the
sixty-four opcodes execute and five trap — so the whole space is reachable by a
program that jumps into data, which is what a misbehaving kernel does. No
chapter says what should happen then. What can be said is what must *not*:

* r0 reads zero, always;
* f0 and f1 read zero, always;
* nothing but `reset` halts the processor;
* the program counter stays on a four-byte boundary.

`InstructionFuzzTests` asserts those four over a deterministic pseudo-random
sequence, in three shapes:

1. **One word at a time**, 40,000 of them, with the registers, psr and fsr
   re-seeded every fifth round.
2. **Free-running**, which is the shape that matters: a megabyte of noise,
   the processor started in the middle of it and let run a thousand cycles,
   twenty-four times over — both byte orders, interrupts on and off. Branches
   go where their bits say, delay slots run real instructions,
   dual-instruction mode comes and goes, traps are taken and returned from, all
   in combination. One instruction at a time never reaches those states.
3. **With translation on**, a directory base pointing into noise, so the page
   walk reads whatever is there.

All of it passes. That is not proof of correctness — it is the absence of the
particular failures a Swift implementation is prone to: an index out of range,
an arithmetic overflow where the operator was not the wrapping one, a shift by
more than thirty-one, a conversion that traps on a value the hardware tolerates.
Those would be crashes rather than wrong answers, and they would be reachable
from guest code, so they are worth ruling out deliberately.

The sequences are seeded, so any failure is reproducible from the seed printed
beside it.

## A second edition as a second source

Three facts in this package were settled by measuring ink rather than reading
text, because the December 1989 scan has them damaged or draws them as figures.
The May 1991 edition of the manual — which covers the N10 and the later N11 — is
the only other source there is, and it was read against them.

**Table 5-1's `db` row.** The 1989 scan's protection cell for the data
breakpoint register reads `,I,t:::~` in the PDF's text layer; it was settled by
rendering the page at 600 dpi and measuring the cell's ink against its
neighbours. The 1991 edition prints the same table as Table 7-1, and its row
reads: "db (Data Breakpoint) 3 **Yes**". The measurement was right.

The rest of that table agrees too — `fir` not writable at all, `psr` protected
in the fourteen bits its footnote lists, `dirbase` yes, `fsr` **no**, `epsr`
yes with the processor type, stepping and DCS fixed at every level. The later
edition adds four registers this processor does not have (`bear`, `ccr` and the
four privileged registers of the N11 at numbers 6 to 11), which is why the
control-register field is three bits wide for six registers.

**KNF and SE.** Both editions give them in identical words, so the readings
behind two of this package's fixes — KNF killing exactly one instruction while
its dual-instruction bit is still interpreted, and SE being written for
denormals, infinities and all NaNs whether or not FTE lets the trap through —
stand on two sources rather than one.

**What the 1991 edition says that the 1989 one does not.** One rule, and it is
about `fir`:

> In single-instruction mode, using a ld.c instruction to read the fir anytime
> except the first time after a trap saves in idest the address of the ld.c
> instruction; in dual-instruction mode, the address of its floating-point
> companion (address of the ld.c - 4) is saved.

The 1989 edition gives only the first half. The second follows from where the
halves of a pair sit — a `ld.c` is a core instruction, so in dual mode it is the
high word and its companion is the word below — but it is not something to infer
without being told, and this core was doing the single-instruction thing in both
modes. It now reads the companion's address, which `SecondEditionTests` checks
by driving the processor into dual mode and asking.

The watchdog count of "30-33 instructions" has no counterpart in the 1991 text
that the archive's OCR can find, so the choice of thirty-three documented in
`Core-unit-instructions.md` still rests on the one edition.

## The manual's own programs, run

Every other test in this package was written from a sentence and checks one
rule. Chapter 8 prints programs instead — the sequences Intel expected
compilers to emit — and running those is a different question: if each rule has
been read correctly on its own, do the instructions still add up to the thing
the example is *for*?

**Example 8-1**, the recommended way to read a misaligned 32-bit value:

```
andnot 3, r8, r9      // Get address aligned on 4-byte boundary
ld.l   0(r9), r10     // Get low 32-bit value
ld.l   4(r9), r11     // Get high 32-bit value
and    3, r8, r9      // Get byte offset
shl    3, r9, r9      // Convert to bit offset
shr    r9, r0, r0     // Set shift count
shrd   r11, r10, r9   // Put 32-bit value into r9
```

Seven instructions that between them need the two logical forms, two loads, two
shifts, the SC field that `shr` writes and `shrd` reads back, and the
little-endian order of memory to be right together. Note the fifth line: `shr`
with r0 as its destination, there only to set SC — the trick the manual relies
on and the reason SC is written by `shr` and not by the other shifts. The test
runs it at all four offsets and compares against the value assembled from the
bytes by hand.

**Example 8-2**, the recommended subroutine entry and exit, is the other kind of
check: the frame the entry code builds must be the frame the exit code takes
apart. It exercises `adds` with a negative constant, the split-offset stores,
`mov` (which is `shl r0, rightOperand, idest`), `bri` with its delay slot doing useful
work, and the stack layout of Figure 8-2 — the return pointer at `4(fp)` and
the old frame pointer at `0(fp)`. Afterwards sp, fp, r1 and the saved local
register must all be exactly as they were, and the processor must be at the
return address.

Both passed first time, which is the result worth having: it is the first check
in this package that nothing was read correctly in isolation and wrongly in
company.

## The state of the package

Measured at the close of the pass that produced everything above.

| | |
|---|---|
| tests | **301**, in 50 suites, all green |
| the four boots | 3.3 and 4.2, MegaPixel and NeXTdimension — **all four**, 161 s |
| benchmark | **173–174 million** instructions a second on an Apple M4 |
| manual citations in the source | 24, 21, 18, 10, 5 and 1 per file |

### What is not modelled, in one place

* the data cache's virtual tags — the cache itself is modelled but tagged by bus
  address, and caches only where the board asserts KEN# (default: nothing);
* Appendix C's timing — one cycle is one instruction, or the two of an aligned
  pair;
* section 7.9.4's per-stage result status — a write to the fsr with the U bit
  set does not inject status into a pipeline's first stage, so a preempted
  pipeline's middle-stage status cannot be restored. Everything section 7.4.2
  describes works regardless.

Four deliberate departures, each argued where it is made: `frcp` and `frsqr`
use host arithmetic rather than the chip's table (the original correct-rounding
claim is superseded by `Hardware-validation-follow-up.md`); the lock
watchdog counts thirty-three of the manual's "30-33"; with traps masked an
operation on an invalid operand is carried out in the host's arithmetic; and an
overflow leaves an infinity, where section 2.6 says the real part generates
none.

### The five bugs this pass found, and where each came from

| what | section that settles it |
|---|---|
| `pfix` and `pftrunc` produced nothing; `fix` wrote half a result | 6.4.3 |
| `fmlow` put a sign where the product's top bit belongs | 6.3.2 |
| `faddp` and `faddz` added 64 bits instead of their fields | 6.6.2.2, 6.6.2.3 |
| a scalar operation left its unit's pipeline standing | 6.2.4 |
| `fxfr` left the graphics pipeline standing | 6.7 |

Every one of them is a rule stated in a chapter and **not** in Appendix A, which
the code had been written from. That is the single most useful thing learned
here: the appendix gives each instruction in isolation, and the chapters give
what happens between them.
