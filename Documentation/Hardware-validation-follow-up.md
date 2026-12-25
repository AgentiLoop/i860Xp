# Local manufacturer-evidence validation follow-up

> Later follow-up: `Manufacturer-routing-and-ROM-evidence.md` completes the Table 6-2
> routing/load review and adds independently examined CS8 firmware-byte tests.
> Its final runs passed 320 tests in 57 suites in debug and release, plus all four
> guest cases. The unresolved-table statements below describe this earlier pass;
> normal-fetch physical wiring and repository-wide originality remain uncertified.

## Scope and boundary

This continues `Independent-evidence-review.md` and `Flagged-section-replacements.md`.
Those documents retain the results and limitations of their earlier revisions. The
masked-T limitation they record is superseded only to the extent described below.

No web searches or new downloads were performed in this continuation.
Existing i860Xp source/tests were inspected; this is not an unexposed
clean-room authorship certification. Neither differing structure nor passing tests
can certify that the entire repository is “100% original.”

The already-local Intel scans and hashes identified in `Independent-evidence-review.md:24–32`
were used. PDF page numbers below are one-based. Temporary OCR and test logs are
under `/tmp/i860-independent-manuals/`; they are not a durable evidence archive.
Delegated review attempts returned no usable report; no conclusions rely on them.

## Disposition by requirement

### I1 / I7 — masked-result T history: corrected, with a bounded claim

Intel 240329-003 §7.4.1, printed 7-6 / PDF 140 explicitly describes a dual-operation
range result retained in T with FTE clear, followed by setting FTE and using T without
a source exception. Three local OCR scales recovered the same sequence
(`t-history-verified.txt`). §6.5, printed 6-16 / PDF 104 separately warns about
cross-precision use of special registers.

The implementation records masked range history on multiplier results, preserves it
through pipeline movement, and transfers it into T with the retiring result's precision.
Only the resolved T input at that precision is exempt; the other three inputs remain
classified (`Sources/DualOperations.swift:72–94`). Direct T writes clear its history;
reset and state comparison include it. Production commits: `9197cf5`, `c513a56`,
`0f40d8b`, `bc1ad91`. Tests: `f412eac`, `e556ba7`.

The initial four range cases failed before the implementation. Focused tests now cover
single/double overflow/underflow, replacement of T, other invalid inputs, changed
precision, reset/state comparison, metadata movement and invalid original operands
(`Tests/TransferHistoryTests.swift:5–81`). The full run exposed one older test that
explicitly expected the former classification policy. Its expectation was corrected
against §7.4.1, retaining the instruction sequence and checking SE remains clear
(`Tests/RestoredPipelineStatusTests.swift:32–49`).

This is not complete range-result fidelity: tagging currently uses the existing
classification of the computed product (`Sources/DualOperations.swift:79–84,125–132`).
It does not implement every wrapped-exponent result described in §7.4.2, printed
7-7–7-8 / PDF 141–142, or prove complete result-exception timing.

### I1 — complete Table 6-2 review: unresolved

The local table extraction still has missing/ambiguous cells, including the PFMAM
row-12 constant selector (`replacement-table-cells.txt:18–34`). Existing routing
expectations (`Tests/DualRoutingTests.swift:5–17,91–95`) were not promoted to an
independent oracle. No additional routing change was justified in this continuation.
The complete-table plan step remains failed/unresolved, not successfully verified.
Reserved PFMAM/PFMSM code 15 remains explicitly a compatibility extension
(`Sources/DualOperations.swift:70–71`).

### I3 / I4 — fetch adapter and protection: focused checks passed

Intel 240330-002 §3.3.5, printed 3-19 / PDF 71 supplies the CS8
pin-level requirement, not NeXTdimension physical wiring. The locally inspected
board-document directory contained clean-room/compatibility documents, not a first-party
board manual establishing the full lane mapping. No new independent wiring evidence
or physical-board measurement was obtained. That evidence gap remains open.

`Tests/FetchBoundaryEvidenceTests.swift:24–43` checks the current adapter's normal
packet reads and ascending eight-byte CS8 reads, including the final aligned address
packet. These tests deliberately label packet ordering as adapter policy, not wiring
proof. The local PRM §7.5, printed 7-8 / PDF 142 says instruction protection is checked
on an external fetch/cache miss. The test at lines 45–62 verifies a supervisor fill,
a user-mode cache hit, then a protection fault after invalidation with no cache fill.
Commit `98f6699`; all three focused tests passed. No cache algorithm was changed.

### I5 / I6 — numerical requirements: sampled validation, no gratuitous rewrite

Direct local OCR of PRM §6.3.2, printed 6-8 / PDF 96 establishes low 53 significand
product bits, product's most significant bit at destination bit 53, undefined upper
ten bits, integer low-word multiplication, and no new source/result exception or
result-status update. The implementation's full-width product was retained
(`Sources/FloatingPointMultiplier.swift:115–125`).

`Tests/NumericEvidenceTests.swift:5–53` adds an independent bit-column addition oracle
for normalized significands and integer low-word projection checks. It masks out the
undefined upper ten result bits and checks status preservation. This is finite vector
coverage, not exhaustive validation of every non-normal operand encoding.

PRM §6.3.3, printed 6-9 / PDF 97 specifies 1/x and 1/√x approximations with absolute
mantissa error below 2^-7, plus source faults for zero and negative square-root operands.
The new tests sample seven exponents and four fractions in both widths and all four
rounding modes, and check zero/signed-zero/negative-source faults
(`Tests/NumericEvidenceTests.swift:55–87`). Residual checks use a stricter tolerance
on these samples, not an all-input proof or a hardware-table oracle. Commit `affd67b`;
all four focused tests passed.

The code performs host division after a separately rounded square root for `frsqr`
(`Sources/FloatingPointMultiplier.swift:130–142`). The earlier correct-rounding claim
was not established. Source comments and the specification, floating-point guide and
verification record now qualify it. No reciprocal arithmetic change was supported by
the sampled checks. All-input bounds, extreme range behavior, mixed precision and
bit-for-bit chip-table equivalence remain unverified.

## Actual acceptance results

All executable production changes and new tests were present for these runs.
Subsequent changes only qualified comments/documentation.

| Invocation | Result |
|---|---|
| `swift test` | 317 tests in 55 suites passed; 67.723 seconds |
| `swift test -c release` | 317 tests in 55 suites passed; 7.590 seconds |
| `i860Xp_MATRIX=1 swift test --package-path ../MacXT -c release --filter i860BootMatrix` | Four guest cases passed; 61.015 seconds |

Logs: `validation-final-debug.log`, `validation-final-release.log`,
`validation-final-guests.log`. The preceding debug run failed one obsolete policy
expectation, which was corrected as described above; the final runs passed.
Per-file builds passed. Existing redundant-attribute warnings were left unchanged.
No new media hashes or reliable integration checkout revision were captured for this
run, so these results are not a hermetic test archive. Successful guest acceptance
does not establish physical lane wiring or provenance.
