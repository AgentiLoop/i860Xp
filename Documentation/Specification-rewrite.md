# Specification-guided rewrite record

## Historical scope and present-day qualification

The dual-mode, sequencing, KNF and delay-slot designs below have been replaced; see
`Sequencing-rewrite.md`.

The sections below record earlier work, including its test results and line numbers;
they are not a description of the current tree. In particular, initial-change item 4
records a per-port decoder that is no longer the present representation:
`Sources/DualOperations.swift:25–58` uses a row-selected `Route` with four ports,
a T-load decision and an optional constant-register destination. A table-shaped
implementation is not, by itself, evidence of copying or of independent origin.
The old item is retained as history, not silently rewritten as a new origin claim.

The source-exception follow-up below describes the present four-resolved-input check
(`Sources/DualOperations.swift:121–128`). The contradictory source comment that
excluded special registers and feedback has been corrected against Intel §7.4.1,
printed p. 7-6. The documented T status-history limitation remains; this correction
does not establish full hardware exception fidelity.

`Independent-evidence-review.md` records the separately inspected manufacturer
passages, explicit host policies, actual new verification and unresolved board
evidence. Its results do not retroactively validate the historical results below
or certify the repository's authorship.

## Scope (historical)

This work revises five initial implementation areas against the Intel manual,
followed by the seven remaining areas listed below.

The requirements reference is Intel 240329-003, December 1989: Table 7-2 and
section 7.8 (reset), sections 4.2.5 and 4.2.7 (translation), sections 6.2–6.3
(pipelines and bypass), section 6.5 and Table 6-2 (dual FP), section 6.8 (dual
instruction mode), Chapter 3's KNF description, and section 7.2 (traps).

## Initial changes retained

1. Reset reconstructs a fresh CPU value and chooses zero for undefined state.
   Failed instruction fetches return nil rather than fabricated instruction bits.
2. ExecutionState stores named Boolean obligations instead of packed internal
   trap/exit flags. Architectural PSR/EPSR encodings remain unchanged.
3. TranslationCache has 64 direct-mapped entries with full page tags and separate
   flags/frame fields. The slot is `(page ^ (page >> 6)) & 63`; a collision
   replaces one entry. This software policy is not a hardware cache model.
4. DualOperations independently decodes each operand port from DPC fields.
   The six-field tuple table, encoded operand constants, substitution flags,
   and temporary compatibility adapters were removed.
5. The initial execution rewrite used a single instruction loop. The follow-up
   below replaces its mode, issue/boundary, and delayed-transfer machinery.

## Follow-up: seven areas

1. **Dual-mode transitions.** `Execution.swift:109–125` uses enabled/continuing
   latches and boundary equations instead of a three-state transition switch.
   Architectural entry, continuation, trailing-pair, and dual-FNOP behavior remains.
2. **Execution sequencing and KNF.** `Execution.swift:18–65` retires fetched
   packets through shared issue logic, followed by boundary handling. KNF skips
   one FP issue; a failed companion preserves retry bookkeeping. Aligned-pair
   host batching remains; this is not a cycle-accurate issue model.
3. **Delay slots.** `Execution.swift:127–145` iterates one instruction or a dual
   pair using the shared issue routine, exits on fetch failure or a pending trap,
   and restores the branch origin before returning to its caller.
4. **Instruction-fetch caching.** `InstructionFetch.swift:2–19` uses two-entry
   recency-ordered sets rather than a single candidate slot. Successful misses
   replace the older entry. Lines 43–49 assemble CS8 bytes in ascending lane
   order. This is host cache policy, not an i860 hardware-cache model.
5. **Precision-mismatch bypass.** `PipelineState.swift:33–39` exposes stored bit
   lanes instead of synthesizing zero for a mismatched precision. The manual
   requires matching bypass precision; behavior outside that requirement is an
   explicit emulator policy, not a hardware-conformance claim.
6. **Mixed-precision multiplier history.** `FloatingPointPipelines.swift:17–31`
   selects retirement from the established depth. A two-to-three-stage transition
   inserts zero; a three-to-two transition drops the old middle stage. Lines
   43–51 update MRP from the new final stage. `DualOperations.swift:21,57` uses
   that same retirement selection for feedback and output.
7. **T/KR/KI representation.** `DualOperations.swift:4–11,93–103` pads single
   fields into 64 bits without rebiasing the exponent; writes replace every bit.
   Single reads unpack those fields; double reads retain the full encoding.
   Pipeline-stage low-half storage is a separate emulator policy, not this format.

## Verification

Each follow-up implementation section was gated by focused tests, full debug and
release suites, and the MacXT four-case boot matrix: NeXTSTEP 3.3 and OPENSTEP 4.2,
with MegaPixel and NeXTdimension for each operating system.

The final gate passed **219 tests in 38 suites** in debug (0.416 seconds) and
release (0.186 seconds), plus **all four integration boots** (200.858 seconds).
The five special-register tests separately passed, including both parameterized
constant-register routes. Logs from this run are local temporary artifacts:

- `/tmp/i860-rewrite2-special-finite.log`
- `/tmp/i860-rewrite2-comment-debug.log`
- `/tmp/i860-rewrite2-comment-release.log`
- `/tmp/i860-rewrite2-final-boots.log`

### Special-register exception follow-up

The all-one reproducer is now retained separately from the finite-value clearing
case (`Tests/SpecialRegisterStorageTests.swift:61–104`). With FTE clear,
the first KR-times-zero product is NaN. The first three instructions load T with
4, 3, and 2 from the seeded multiplier stages; the fourth loads that NaN product.
KR and KI become zero, but T does not. This is a regression for the emulator's
masked arithmetic policy, not a claim about hardware NaN payloads or masked results.

Intel 240329-003 section 6.5 (printed page 6-16) gives the four-instruction clearing
sequence. Section 7.4.1 (page 7-6) also requires source faults for exceptional
adder/multiplier inputs and says a source fault does not advance the pipeline.
Chapter 3's FTE description (page 3-9) permits masking floating-point traps.
These passages do not establish an unconditional arbitrary-NaN clearing guarantee.
No NaN-times-zero-to-zero special case has been introduced.

The investigation exposed a separate concrete bug: dual operations checked only
the encoded fsrc registers, before special-register routing and bypass selection.
`Sources/DualOperations.swift:61–76` now checks all four resolved arithmetic
inputs, using source precision for multiplication and result precision for addition.
With FTE enabled, exceptional inputs set SE/FT and stop before destination,
special-register, or pipeline writes. With FTE disabled, SE is recorded and the
existing arithmetic continues. A register used only for a constant load is not
incorrectly treated as an arithmetic input on that instruction.

`Tests/DualSourceExceptionTests.swift:5–88` covers T/KR/KI with subnormal,
infinite, quiet-NaN, and signaling-NaN values across .ss/.sd/.dd; both FTE settings;
forwarded operands; multiplier feedback; constant-only loads; and instruction
execution reaching a floating-point trap.

Follow-up verification passed **226 tests in 39 suites** in debug (0.427 seconds)
and release (0.190 seconds), and **all four integration boots** (197.697 seconds).
Logs: `/tmp/i860-special-final-debug.log`, `/tmp/i860-special-final-release.log`,
`/tmp/i860-special-final-boots.log`, and `/tmp/i860-dual-source-focused.log`.

Remaining limit: section 7.4.1 describes a masked-result/status-history case where
an invalid T operand need not cause a later source exception. This change classifies
resolved operand bits; it does not add that hardware status-history model or prove
arbitrary-bit-pattern clearing on physical hardware.

### Software-restored pipeline status follow-up

Intel 240329-003 section 3.8 (printed pages 3-8 through 3-10) defines U-controlled
FSR writes into both units' first stages. Saved status advances independently with
each unit and becomes visible at its last stage. Section 7.4.1 (page 7-6) uses this
mechanism to insert an exceptional value with normal result status while preserving
the other unit's saved status.

Implemented the software-restoration path in PipelineState.swift:1–36,
ControlInstructions.swift:69–78, FloatingPointPipelines.swift:33–65, and
FloatingPointExceptions.swift:128–190. It preserves explicit normal status,
add-one/exponent fields, and resident status across masked reports. Stage equality
includes the metadata and reset discards it. Restored pipeline faults report RR zero.

Tests/RestoredPipelineStatusTests.swift covers restoration, independent
unit advancement, normal-status insertion, two/three-stage multiplier depth, masked
reports, reset/state comparison, scalar overwrite, and instruction trap entry.
The restoration regression failed before implementation; all eight tests now pass.
Full verification passed 234 tests in 40 suites in debug (0.428 seconds) and release
(0.188 seconds), plus all four integration boots (203.585 seconds). Logs:
/tmp/i860-status-reproducer.log, /tmp/i860-status-lifecycle.log,
/tmp/i860-status-final-debug.log, /tmp/i860-status-final-release.log, and
/tmp/i860-status-final-boots.log.

This is a partial fix, not the complete T exception-history model. Section 7.4.1
warns that masked underflow/overflow can leave a T operand that does not later
source-trap. Section 7.4.2 (page 7-8) also describes truncated-exponent exceptional
results. The current host-IEEE arithmetic and operand-bit classification have not
been replaced with that result encoding. The instruction-generated regression
(lines 32–49) records current behavior: masked overflow reaches T as infinity, and
using T after enabling FTE source-traps. It is not a hardware-conformance assertion.
No blanket exemption for values produced with traps masked was introduced.

Ordinary arithmetic status production and deferred-report timing are unchanged;
restored status is not a complete per-stage arithmetic-status model. Restored stages
do not carry an originating fdest for load/ixfr overlap reporting; that path retains
its existing arithmetic bookkeeping. Arbitrary-NaN clearing and complete hardware
T behavior remain unresolved.

## Performance observation

The final release benchmark reported 100,000,000 instructions in 0.61 seconds,
165.0 million instructions/second, with r9 = 12,499,999. Its test duration was
0.606 seconds (`/tmp/i860-rewrite2-final-benchmark.log`). These are single-run
observations, not a controlled before/after comparison. Boot times are integration
results, not controlled performance measurements.

## Retained limitations

- The software TLB does not implement RC/RB hardware cache-test modes.
- Precision-mismatch bypass and pipeline high-half retention are emulator policies.
- Special-register padding tests do not establish every cross-precision trap case
  or arbitrary-bit-pattern initialization behavior.
- Reserved encodings and pre-existing exception semantics were not exhaustively
  rederived. Focused regression coverage is not exhaustive architectural coverage.
- Aligned-pair batching remains.
- No timing-accurate hardware model or guarantee of
  regression-free operation is claimed. Passing tests are not proof of equivalence.

## Reproduction

Run `swift test` and `swift test -c release` in i860Xp.
Run `i860Xp_MATRIX=1 swift test --package-path ../MacXT -c release --filter i860BootMatrix`
for the integration gate, with its existing boot media available.
Run `i860Xp_BENCH=1 swift test -c release --filter benchmark` for the loop benchmark.
