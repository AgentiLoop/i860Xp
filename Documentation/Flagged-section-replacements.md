# Targeted implementation replacements

## Scope

This is the production-code replacement follow-up to `Independent-evidence-review.md`.
It replaces the dual-operation, execution and instruction-fetch sections, not the whole core. The
earlier record describes the earlier comment/documentation-only work through
`c4a23b6`; its statements about the then-current Route and PairCursor implementation
are historical after these replacements.

The existing i860Xp implementation and tests were read to preserve its interface and
compatibility contract. This is therefore not a claim that the implementer was
unexposed to the existing i860Xp implementation, nor a certification of its history.
Architectural encodings and required behavior intentionally remain compatible.

## Replaced sections

| Finding | Commit | Replacement and retained boundaries |
|---|---|---|
| I1 | `110f7bd` | `Sources/DualOperations.swift:16–100`: removed Route, Port and Snapshot; select the four arithmetic inputs independently, capture retiring stages and register values before writes, and select T/K loads separately. Arithmetic helpers and exception policy are retained. |
| I2 | `9a7eeaa` | `Sources/Execution.swift:24–118`: replaced the separate first-cycle/run-loop structure with one post-tested scheduling loop; replaced PairCursor with explicit lower/upper phases and a shared single-word retirement gate. Existing KNF, dual-transition, interlock and interrupt helpers, quiet lane and trace backend are retained. |
| I3 | `a593702` | `Sources/InstructionFetch.swift:101–143`: replaced shift/OR assembly with a byte-addressed packet and explicit little-endian decoding. Normal reads keep upper-word-then-lower-word bus order; CS8 reads keep ascending byte-address order. Translation failure remains optional; cache policies and debugger behavior are retained. |

These are executable implementation changes, not just renamed variables or comments.
They also do not claim that every line of the three files was rewritten.

## Requirement inputs and limits

The local Intel scans identified and hashed in `Independent-evidence-review.md`
were reused. Directly read for this replacement:

- 240329-003 §6.5, printed pp. 6-14–6-17 (PDF 102–105): arithmetic precisions,
  pre-advance operand access, special-register packing, four input ports and Table 6-2.
- The existing full-page, positioned and cropped-cell OCR for Table 6-2, followed by
  another cropped-cell extraction with wider margins. Combining these readings
  recovered additional T cells. Some cells remain unreliable in OCR (notably the
  PFMAM row-12 constant selector); this work does not close the earlier complete-table
  verification gap. The existing routing tests also remain compatibility evidence.
- 240329-003 §6.8, printed p. 6-40 (PDF 128): aligned dual pairs, mode transition
  delays and execution of both words in a dual delay slot.
- 240330-002 §3.3.5, printed p. 3-19 (PDF 71): serial CS8 transfers on D7..D0 and
  the low address pins. This does not independently prove the board mapping.

Single-mode batching, run budgets, attention polling and the byte-lane adapter
contract remain explicit host/compatibility choices. No new physical board evidence
was acquired. Reserved PFMAM/PFMSM DPC 15 retains the prior deterministic extension;
Table 6-2 does not specify hardware behavior for it. Masked-result T history remains
an existing limitation. Cache/fault handling, reciprocal arithmetic and `fmlow`
were outside the scope of these replacements.

## Verification

All three production replacements built successfully before their individual commits.
The focused runs passed: routing/source/special-register tests (13 tests, 3 suites),
execution/dual/KNF/interlock tests (28 tests, 5 suites), and fetch/paging/cache/bus-fault
tests (27 tests, 3 named suites).

After all three replacements:

- `swift test`: 307 tests in 52 suites passed, reported duration 54.341 seconds.
- `swift test -c release`: 307 tests in 52 suites passed, 8.277 seconds.
- `i860Xp_MATRIX=1 swift test --package-path ../MacXT -c release --filter i860BootMatrix`:
  all four NeXTSTEP 3.3 / OPENSTEP 4.2, MegaPixel / NeXTdimension cases passed,
  62.723 seconds.

Logs are `/tmp/i860-independent-manuals/replacement-*.log`; they are temporary,
not a durable test archive. Builds retain the existing redundant-attribute warnings
in Rounding.swift. No performance benchmark or proof of complete hardware fidelity
was performed. Passing regressions do not certify historical authorship.
