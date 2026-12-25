# The floating-point unit, from Chapter 6 and Appendix A

`Sources/FloatingPoint.swift` is the floating-point decoder; the adder is in
`FloatingPointAdder.swift`, the multiplier in `FloatingPointMultiplier.swift`, the
graphics unit in `GraphicsInstructions.swift` and the dual operations that drive
the first two at once in `DualOperations.swift`.

## The pipelines

Appendix A states each pipelined instruction the same way: "fdest ← last stage
adder result. Advance A pipeline one stage. A pipeline first stage ← fsrc1 +
fsrc2." The register is written from the stage that is about to fall out, and
the new result enters at the other end.

Depths: the adder has three stages; the multiplier has three for
single-precision sources and two for double; the graphics unit has one; the
load pipe has three. `pfmul3.dd` is the multiply that asks for three stages with
doubles.

Four bits of the fsr say what precision each pipeline's last stage holds —
"LRP (Load Pipe Result Precision), IRP (Integer (Graphics) Pipe Result
Precision), MRP (Multiplier Pipe Result Precision), and ARP (Adder Pipe Result
Precision) aid in restoring pipeline state after a trap or process switch. Each
defines the precision of the last-stage result in the corresponding pipeline …
These bits cannot be changed by software." They are bits 26 to 29, read off
Figure 3-5 (see `i860-registers.md` on the `main` branch for how the figures
were measured). The file updates one of them at each advance; nothing else
writes them.

## Dual operations — Table 6-2

`pfam` and `pfsm` multiply and add (or subtract) in one instruction; `pfmam` and
`pfmsm` are the same with the multiplier's last stage put wherever the adder's
would have been. Section 6.? of the manual lists what the four-bit DPC field
chooses:

1. operand 1 of the multiplier: KR, KI or fsrc1;
2. operand 2 of the multiplier: fsrc2, the multiplier's last stage, or the
   adder's;
3. operand 1 of the adder: fsrc1, T, the multiplier's last stage, or the
   adder's;
4. operand 2 of the adder: fsrc2, the multiplier's last stage, or the adder's.

Table 6-2 then gives all sixteen rows twice — once for the `pfam`/`pfsm`
classes and once for `pfmam`/`pfmsm`. Reading both halves out of the PDF's text
layer shows that the second half is the first with **every "A result" replaced
by "M result"**, and nothing else changed:

| DPC | pfam mnemonic | M op1 | M op2 | A op1 | A op2 | T load | K load |
|---|---|---|---|---|---|---|---|
| 0000 | r2p1 | KR | src2 | src1 | M result | no | no |
| 0001 | r2pt | KR | src2 | T | M result | no | yes |
| 0010 | r2ap1 | KR | src2 | src1 | A result | yes | no |
| 0011 | r2apt | KR | src2 | T | A result | yes | yes |
| 0100 | i2p1 | KI | src2 | src1 | M result | no | no |
| 0101 | i2pt | KI | src2 | T | M result | no | yes |
| 0110 | i2ap1 | KI | src2 | src1 | A result | yes | no |
| 0111 | i2apt | KI | src2 | T | A result | yes | yes |
| 1000 | rat1p2 | KR | A result | src1 | src2 | yes | no |
| 1001 | m12apm | src1 | src2 | A result | M result | no | no |
| 1010 | ra1p2 | KR | A result | src1 | src2 | no | no |
| 1011 | m12ttpa | src1 | src2 | T | A result | yes | no |
| 1100 | iat1p2 | KI | A result | src1 | src2 | yes | no |
| 1101 | m12tpm | src1 | src2 | T | M result | no | no |
| 1110 | ia1p2 | KI | A result | src1 | src2 | no | no |
| 1111 | m12tpa | src1 | src2 | T | A result | no | no |

`DualOperations.swift` selects each of the four operands separately from these
columns; for `pfmam`/`pfmsm` the entries that read "A result" take the
multiplier's.

T and K: "the transfer register T can store the last-stage result of the
multiplier pipeline and subsequently supply that value to the adder pipeline in
place of fsrc1", and K takes fsrc1 into KR or KI as the multiplier's first
operand says. A single-precision value goes into those 64-bit registers
unconverted, in the low half — which is why the manual warns that one left
there "can cause floating-point traps if a double-precision operation is later
performed referencing one of these registers".

## A scalar operation empties its unit's pipeline

Section 6.2.4 is titled "Transition between Scalar and Pipelined Operations" and
is the only place that says what a scalar operation does to the pipeline it
shares with the pipelined ones:

> When a scalar operation is executed in the adder, multiplier, or graphics
> unit, it passes through all stages of the pipeline; therefore, any unstored
> results in the affected pipeline are lost. To avoid losing information, the
> last pipelined operations before a scalar operation should be dummy pipelined
> operations that unload unstored results from the affected pipeline.
>
> After a scalar operation, the values of all pipeline stages of the affected
> unit (except the last) are undefined. … Note that the pfld pipeline is not
> affected by scalar fld and ld instructions.

Appendix A does not mention it, and this core did not have it: a scalar `fadd`
computed its answer, wrote the register and left the adder's three stages
exactly as they were, so a later `pfadd` would hand back a result the real
processor had thrown away three instructions earlier.

Now a scalar operation leaves its unit holding only its own result — the last
stage keeps it, which section 7.4.2 relies on ("when a trap occurs, the last
stage of the affected unit contains the result of the scalar operation"), and
the stages behind it are emptied. All three units are affected and all three
were wrong: the adder, the multiplier (at whichever of its two depths), and the
graphics unit.

The load pipe is the exception the manual names, and this core already had that
right: a scalar `fld` does not advance or disturb it.

`ScalarPipelineTests` fills a unit with three pipelined operations, runs a
scalar one, and drains the unit: what comes out must be the scalar's result.
With the fix stashed, all three fail and hand back the stale pipelined value.

### fxfr costs the graphics unit its result

The same rule reaches one instruction that does not look like floating-point
arithmetic at all. Section 6.7:

> The 32-bit floating-point register selected by fsrc1 is stored into the
> (32-bit) integer register selected by idest. … This scalar instruction is
> performed by the graphics unit. When it is executed, the result in the
> graphics-unit pipeline is lost.

Appendix D says the same more quietly, by listing `fxfr` under **G**. It is a
scalar graphics operation, so section 6.2.4 governs it like any other — except
that it has no graphics result of its own to leave behind, so the unit is left
empty rather than holding anything. This core treated it as a register move
with no side effect.

### What section 6.4.2 confirms

The compares were read at the same time and needed no change. "There are no
corresponding scalar versions of the floating-point compare instructions", which
is why they always advance the adder here; "compares never cause result
exceptions when the result is stored. They do trap on invalid input operands",
which is exactly how they are wired — a source-exception check and no result
status; and the senses are as implemented, with `pfle` the inverted one: "CC
cleared if fsrc1 ≤ fsrc2, else set".

## The graphics adds carry

Appendix A gives `faddp` and `faddz` as "fdest ← fsrc1 + fsrc2". The 1989 manual then speaks of
"four 16-bit interpolations at a time", which this package once took to mean four separate adds.
The May 1991 manual (240875-001, pages 8-32 and 8-34) rules that out: the instruction "does not
treat pixels individually; instead, it adds their operands exactly as fiadd.dd does - in one
64-bit operation", and "Interpolation algorithms should compensate for the carry." Only the
effect on MERGE differs from `fiadd.dd`.

## The graphics instructions

`faddp` adds and then loads MERGE from the sum as **Table A-2** says, which is
the one place the pixel size changes the shift as well as the fields:

| pixel size | fields loaded | right shift |
|---|---|---|
| 8 | 63…56, 47…40, 31…24, 15…8 | 8 |
| 16 | 63…58, 47…42, 31…26, 15…10 | 6 |
| 32 | 63…56, 31…24 | 8 |

`faddz` is fixed: "shift MERGE right 16 and load fields 31…16 and 63…48".
`form` is "fdest ← fsrc1 OR MERGE" then "MERGE ← 0".

The two Z-buffer checks are spelled out field by field in Appendix A:

> Consider fsrc1, fsrc2, and fdest as arrays of two 32-bit fields … PM ← PM
> shifted right by 2 bits. FOR i = 0 to 1 DO PM[i + 6] ← fsrc2(i) ≤ fsrc1(i)
> (unsigned); fdest(i) ← smaller of fsrc2(i) and fsrc1(i) OD. MERGE ← 0.

`fzchks` is the same with four 16-bit fields, a shift of four, and PM[i + 4].

## Rounding

The host rounds to nearest. When the fsr asks for another mode the error of the
nearest result is recovered exactly — two-sum for an addition, a fused
multiply-add for a multiply or a divide — and its sign says which neighbour to
take. RM is fsr bits 3…2: 0 to nearest, 1 down, 2 up, 3 toward zero.

`fix` rounds as RM says and `ftrunc` toward zero; both deliver "a 64-bit value
with low-order 32 bits equal to integer part of fsrc1 rounded", and what will
not fit saturates.

## What a second pass found

Two instructions were doing something the manual does not say. Both were found by
reading section 6.3.2 and section 6.4.3 against the code rather than against the
summary in Appendix A, which states the same rules more briefly.

### The conversions are adder instructions

Section 6.4.3 gives four of them and one sentence that settles their shape:

> The instructions fix, pfix, ftrunc, and pftrunc must specify double-precision
> results. The low-order 32 bits of the result contain the integer part of fsrc1
> represented in twos-complement form. For fix and pfix, the integer is selected
> according to the rounding mode specified by RM in the fsr. The instructions
> ftrunc and pftrunc are identical to fix and pfix, except that RM is not
> consulted; rounding is always toward zero.

Two things follow that this core had wrong.

* **The result is 64 bits.** `fix` wrote the low register only and left whatever
  was in the high half of the pair. The result is a 64-bit value whose low 32
  bits are the integer; the rest is unspecified, and zero is now written there.
* **The pipelined forms go through the adder.** Appendix A spells it out —
  "fdest ← last stage adder result. Advance A pipeline one stage. A pipeline
  first stage ← 64-bit value with low-order 32 bits equal to integer part of
  fsrc1 rounded" — and this core instead wrote the converted value straight to
  the register and then overwrote it with zero. A `pfix` therefore produced
  nothing at all, and the conversion never reached the pipeline that a following
  `pfadd` or `pfamov` would have pushed along. `pfix` and `pftrunc` are now
  ordinary adder instructions: three of them fill the pipe and the fourth brings
  the first result out, which is what `FloatingPointPipelineTests` checks.

The same section says these instructions "signal overflow if the integer part of
fsrc1 is bigger than what can be represented as a 32-bit twos-complement
integer". This core raises no result exceptions, so the value saturates instead;
that is the documented departure below, not a new one.

### fmlow's bit 53 is not a sign

Section 6.3.2:

> fdest ← low-order 53 bits of (fsrc1 mantissa × fsrc2 mantissa)
> fdest bit 53 ← most significant bit of (fsrc1 mantissa × fsrc2 mantissa)
> … The high-order 10 bits of the result are undefined.

Bit 53 was being set from the exclusive-or of the two operands' sign bits. That
is not in the manual under any reading. It is the top bit of the significands'
product, which is the useful thing: two normalised significands lie in [1, 2),
their product in [1, 4), and that bit is the carry saying the product needs
renormalising — exactly what an extended-precision multiply routine tests.

The manual never says whether its "mantissa" carries the leading one the format
implies. This core takes it, which makes the product 106 bits wide and its most
significant bit number 105. The choice does not disturb the one thing the
section states operationally:

> An fmlow can perform 32-bit integer multiplies. Two 64-bit values are formed,
> with the integers in the low-order 32 bits. The low-order 32 bits of the
> result are the same as the low-order 32 bits of an integer multiply.

With integers a and b in the low 32 bits the product is ab + 2^52(a + b) + 2^104,
and neither added term reaches bit 31. `fmlowMultipliesThirtyTwoBitIntegers`
checks that against Swift's own multiplication, including the wrapping case.
This matters more than it looks: the i860 has no integer multiply instruction,
so fmlow is how compiled code multiplies.

Both changes were made as experiments, since neither is visible in a unit test of
the board: all four headless boots still reach the Workspace with them in place.

## Source exceptions, from section 7.4.1

The fsr's own description of SE:

> SE (Source Exception) is set when one of the source operands of a
> floating-point operation is invalid; it is cleared when all the input operands
> are valid. Invalid input operands include denormals, infinities, and all NaNs
> (both quiet and signaling). Trap handler software can implement IEEE-standard
> results for operations on these values.

And section 7.4.1 on what follows: "all exceptional operands (including
infinities, denormalized numbers and NaNs) cause a floating-point fault and set
SE in the fsr. Source exceptions are reported on the instruction that initiates
the operation. For pipelined operations, the pipeline is not advanced."

This is the i860's most surprising arrangement, and worth stating plainly: on
this processor a denormal, an infinity or a NaN **is not something the adder and
multiplier compute with**. They trap, and software produces the IEEE result.
That is what "these data types are implemented by software" means in section
7.4's list.

Until this pass the only source exception here was `frcp` or `frsqr` of zero.
Now every instruction Appendix D marks SE tests the operands it reads from
registers — `fadd`, `fsub`, `fmul`, `fmul3`, `famov`, `fix`, `ftrunc`, the three
compares, the dual operations, and the pipelined form of each — and `frcp` and
`frsqr` keep their own rules on top of it.

Three details the manual settles:

* **Zero is valid.** It shares the zero exponent with the denormals and is not
  one: the fraction decides.
* **FTE gates the trap, not the bit.** "The FTE bit, if clear, disables all
  floating-point traps", so SE is written either way, and with traps masked the
  operation is carried out — in this core by the host's IEEE arithmetic, which
  is the departure recorded below.
* **Only register operands are tested.** The manual says so by example: a dual
  operation run with traps masked can leave an invalid value in T, and when a
  later instruction uses it, "an invalid operand … does not cause a source
  exception". T, KR, KI and the pipeline stages hold values the unit itself
  made, and are not re-examined.

The graphics unit is not marked SE and does not test anything: `fiadd` and the
rest take their operands as integers, where no bit pattern is invalid. Neither
does `fmlow`, which section 6.3.2 says "does not cause source- or
result-exception traps".

This was an experiment — if the board's kernel ran with FTE set and computed
with infinities, the new trap would have stopped it. All four headless boots
still reach the Workspace.

## Result exceptions, from section 7.4.2

The other half of the floating-point fault, and the harder half, because it is
not reported where it happens.

> Overflow. The absolute value of the rounded true result would exceed the
> largest finite number in the destination format.
> Underflow (when FZ is clear). The absolute value of the rounded true result
> would be smaller than the smallest finite number in the destination format.
> Inexact result (when TI is set). The result is not exactly representable in
> the destination format … This exception occurs frequently and indicates that
> some (generally acceptable) accuracy has been lost.

Three conditions, two of them conditional on a bit of the fsr — which is the
only thing that makes the class usable at all, since an inexact result is the
ordinary case for floating-point arithmetic and FTE enables every trap at once.

### Deferred reporting

> Result exceptions are reported on the next floating-point, fst.x, or pst.x
> (and sometimes fld, pfld, ixfr) instruction after the scalar operation. …
> When a trap occurs, the last stage of the affected unit contains the result of
> the scalar operation. The result is also written to the register indicated by
> the RR field. … Pipelined operations. Result exceptions are reported when the
> result is in the last stage and the next floating-point, fst.x or pst.x …
> instruction is executed. When a trap occurs, the pipeline is not advanced, and
> the last stage results (that caused the trap) remain unchanged.

So an operation that overflows does not trap; it leaves a mark, and the *next*
floating-point instruction, `fst` or `pst` takes the trap instead and does not
itself run. That instruction is where the fsr's status bits become readable:
"the result-status bits of the affected unit are undefined until the point that
result exceptions are reported", which is why this core keeps them aside until
then rather than writing the fsr at every operation.

`fld`, `pfld` and `ixfr` report **sometimes**, and the manual says exactly
when: "the instructions fld, pfld and ixfr report result exceptions when the
fdest of these instructions overlap the fdest of the instruction that caused
the exception".

That is the one place the deferred report depends on *which registers* are
involved rather than merely on what instruction comes next, and the reason is
plain once stated: the owed result is still sitting in a register, and a load
about to write over it would destroy the evidence the trap handler needs. A
load somewhere else leaves it alone, says nothing, and the exception waits for
an instruction that does report it.

So the record of an owed result carries its register and whether it filled a
pair — a double result occupies two, and a load of either one overlaps it. A
`fld.q` covers four registers and overlaps correspondingly more. `ixfr`, which
is in the same sentence, covers one.

### What is watched, and what it costs

Appendix D's RE column says which instructions can raise one: the adder and
multiplier arithmetic and the conversions. Not `famov`, not the compares —
"A pipeline first stage is undefined, but no result exception occurs" — not
`fmlow`, and not the graphics unit.

The conversions have their own rule, from section 6.4.3: they "signal overflow
if the integer part of fsrc1 is bigger than what can be represented as a 32-bit
twos-complement integer. Underflow and inexact are never signaled."

Detecting the three conditions is cheap here for one reason: after section
7.4.1, **the operands are known to be finite**. An infinite result can only be
an overflow, and a result below the smallest normal can only be an underflow —
there is nothing else it could have come from. Inexactness is the residual the
rounding machinery already computes: a two-sum for an addition, a fused
multiply-add for a multiplication.

All of it is skipped unless FTE is set, which the manual permits in the same
sentence that makes the bits undefined until a report.

## What Chapter 2 adds

Chapter 2 defines the processor's values, and it states the rule behind section
7.4.1 more plainly than section 7.4.1 does:

> Not all possible values are directly supported by the i860 microprocessor. The
> supported values are the normals and the zeros, both positive and negative.
> Other values are not generated by the i860 microprocessor, and, if encountered
> as input to a floating-point instruction, they trigger the floating-point
> source exception. Exception-handling software can use the unsupported values
> to implement denormals, infinities, and NaNs.

Two things follow. The first confirms what this core does: a denormal, an
infinity or a NaN as an *input* is a source exception, and a zero — of either
sign, which is the case worth pinning since it shares an exponent with the
denormals — is an ordinary operand.

The second is about *outputs*, and it is a departure this core had not named.
"Other values are not generated by the i860 microprocessor": the real part never
produces an infinity, a denormal or a NaN at all. An overflow sets AO or MO and
leaves whatever it leaves for the handler to replace, which is why section 7.4.2
calls the result-status bits undefined until they are reported. This core
computes with the host's IEEE arithmetic, so an overflow leaves an infinity and
an underflow a denormal or a zero. With traps enabled that is invisible — the
handler is entered either way — and with them masked it is a departure, named
here and in the README.

Section 2.4 settles the register pairing: "a double real value occupies an
even/odd pair of floating-point registers. Bits 31…0 are stored in the
even-numbered floating-point register; bits 63…32 are stored in the next higher
odd-numbered floating-point register." Section 2.5 settles the pixel unit:
"regardless of the pixel size, the i860 microprocessor always operates on 64
bits worth of pixels at a time." Both are what this core does, and
`DataTypeTests` now says so.

## Pipeline preemption, and the one mechanism not modelled

Section 7.9 is written for a trap handler that has to put a pipeline back the
way it found it. Most of what it describes is state this core keeps and a
handler here can reach:

* the load pipe is emptied by "performing three pfld instructions to a dummy
  address", and it is three stages deep here;
* "the graphics pipeline has only one stage. To flush the pipeline, execute a
  pfiadd f0, f0, idest", which is what one does here;
* "the only other state information for the graphics unit resides in the PM
  bits of psr, the IRP bit of the fsr, and in the MERGE register" — all three
  are here, MERGE readable with `form` as the section says;
* the fsr's U bit "does not remain set; it always appears as zero when read",
  which it does not and does.

`PipelinePreemptionTests` checks each of those.

One mechanism in section 7.9.4 is **not** modelled, and it is worth stating
precisely rather than vaguely:

> When storing to fsr with the U-bit set, the result-status bits are loaded into
> the first stage of the pipelines of the floating-point adder and multiplier.
> The updated result-status bits of a particular unit (multiplier or adder) are
> propagated one stage for each pipelined floating-point operation for that
> unit. When they reach the last stage, they override the normal result-status
> bits computed from the last-stage result.

That is a per-stage result status: each stage of the adder and multiplier
carries its own, and a write with U set injects one at the front for the
pipeline to carry forward. This core keeps a single pending status per unit
rather than one per stage, which is enough for everything section 7.4.2
describes — a result exception is reported from the last stage, and that is
what the single status holds — but not enough to restore a preempted pipeline's
*middle* stages. A handler that saves and reloads them gets the values back,
since those are the stage contents, but not their result status.

What this costs in practice: an operating system that preempts an i860 in the
middle of a pipelined sequence and resumes it can lose the knowledge that a
middle-stage result had overflowed, so the exception would be reported late or
not at all. Nothing else is affected, and the fsr's status bits still "always
reflect the last-stage result status", which is what software reads them for.

## Deliberate departures

* Intel §6.3.3 specifies `frcp` as an approximation to 1/x and `frsqr` to 1/√x,
  with absolute mantissa error < 2⁻⁷. This core uses host division and, for `frsqr`,
  a separately rounded host square root. The prior correct-rounding claim was
  not established. Finite sample tests are not an all-input error-bound proof
  or evidence of bit-for-bit hardware-table equivalence.
* No result exception is raised but the source exception of `frcp` and `frsqr`,
  and then only while FTE in the fsr lets floating-point traps through.
* `pfgt`, `pfle` and `pfeq` push an empty stage into the adder: "A pipeline first stage is
  undefined, but no result exception occurs".
