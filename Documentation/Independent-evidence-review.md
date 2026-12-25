# Independent-evidence follow-up

## Scope and exposure boundary

This follow-up starts from i860Xp revision `eb2bc43e294708e6a061c45f719011ea0f90f07f`.
The reviewed change set through `969b110` contains documentation, source-comment
corrections and new host-policy tests; it changes no production executable logic.
The work used i860Xp material, Intel manuals, and MacXT integration
documentation/tests. This review does not establish the exposure or authorship
history of earlier contributors. No claim of “100% original” repository-wide
provenance can be made from this work.

## Manufacturer evidence actually inspected

PDF page numbers below are one-based scan pages; printed pages are separate.
The archive filenames identify the following scans of Intel's manuals:

| Reference | Archive filename | SHA-256 |
|---|---|---|
| PRM | `240329-003_i860_64-Bit_Microprocessor_Programmers_Reference_Dec89.pdf` | `e13bfac70b4aa727d9f0938455b1ed109d302980a42090ef9f88f5309b95c8e6` |
| Hardware | `240330-002_i860_64-Bit_Microprocessor_Hardware_Reference_Dec89.pdf` | `f23e990a3fc592e0f2a1a4753d2f73e9529f18b657f1993dca33041985889f8f` |

The PRM scan title page (PDF 5) says 1990, although the archive filename says
December 1989. Publication number, scan hash and printed page identify the source;
the filename is not treated as proof of the title-page date. The May 1991 family
manual cited in older project comments was not a second complete validation here.

| Inspected passage | Printed pages / PDF pages | Use and limits |
|---|---|---|
| PRM §6.5, including Table 6-2 | 6-14–6-17 / 102–105 | Four arithmetic ports, operand timing, special-register formats and feedback routing. OCR and cropped-cell extraction did not reliably recover every table cell; this is not a completed row-by-row certification. |
| PRM §6.8 | 6-40–6-42 / 128–130 | Dual pairs, alignment, transitions and delayed transfers; not a Swift scheduling budget specification. |
| PRM §7.2 | 7-2 / 136 | Trap context; not a justification for every host service boundary. |
| PRM §7.4.1 | 7-6 / 140 | Four resolved dual-operation inputs and the masked-result T-history exception. |
| PRM §7.7 | 7-9 / 143 | Interrupt requirements; does not prescribe the host's `needsAttention` API. |
| PRM Appendix A | A-1 / 197 | Selected instruction-summary page, not the whole appendix. |
| PRM Appendix B | B-1–B-3, B-8 / 211–213, 218 | Selected encodings and dual-operation entries; table extraction limitations remain. |
| PRM Appendix D | D-2–D-3 / 226–227 | Selected pipeline-use tables. |
| Hardware §3.3.5 | 3-19 / 71 | CS8 instruction transfers use D7..D0; BE2#..BE0# supply A2..A0. This is processor-pin evidence, not a complete NeXTdimension board map. |

Scans were read with PDFKit/Vision OCR, including cropped Table 6-2 cells. Unreadable
cells were not filled by assuming the implementation is correct. Temporary downloads,
OCR output and test logs are under `/tmp/i860-independent-manuals/`; they are not a
durable evidence archive. This record preserves source identities and outcomes, not
all raw evidence. No physical-board measurement or independent ROM disassembly was
performed. No first-party NeXT board manual establishing the complete lane mapping
was obtained; that absence is an open evidence gap, not proof no such manual exists.

## Acceptance record by finding

Source anchors in this section use revision `a7cc1d4` unless stated otherwise.
The later `969b110` changes only the scope qualification in the dual-operation header.

| Finding | Evidence and disposition | Changes / verification / remaining work |
|---|---|---|
| I1 | **Partly confirmed requirement; unresolved complete table audit.** PRM §6.5 supports the architectural routing inputs and feedback distinctions. The Swift representation remains discretionary (`Sources/DualOperations.swift:25–58,76–112`). | No routing rewrite. Header now limits the scope of independent checking. Thirteen focused tests in three suites passed, plus full suites below; regression agreement does not resolve unreadable table cells. A complete independent transcription and row-by-row check is still required, including reserved encodings and holding-register loads. |
| I2 | **Explicit host policy; documentation corrected.** PRM §§6.8, 7.2 and 7.7 do not mandate single-mode host pair batching or the Swift instruction budget. The run-budget description is qualified in `Documentation/Clean-room-specification.md:329–344`. | Added four tests in `Tests/ExecutionPolicyTests.swift:7–46`: nonpositive budgets, low/high pair entry, attention already set at entry, and a dual delayed branch executing three instructions for budget one. Expectations describe the existing host contract, not measured interrupt timing. The budget is a stopping threshold, not an exact issue cap. Focused sequencing/policy run: 11 tests in two suites passed. This is not exhaustive validation of optimized paths or physical interrupt latency. |
| I3 | **Processor CS8 requirement confirmed; board mapping unresolved.** Hardware §3.3.5 supplies pin-level facts. MacXT `Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md:6,302–347` is implementation/compatibility evidence and refers back to i860Xp. | Qualified `Sources/InstructionFetch.swift:18–22`, `Documentation/Bus-and-storage.md:21–26,64–82`, and `Documentation/Clean-room-specification.md:541–547`. Lane behavior unchanged. Four guest boots passed, but fixtures and boots are not a complete physical-wiring derivation. |
| I4 | **No new hardware derivation; no rewrite.** Cache/fault behavior was retained. | No cache/fault behavior changed. The full regression suites passed; no new complete hardware-cache derivation is claimed. |
| I5 | **Deferred independent numerical validation.** Error bounds, correct rounding and hardware-table equivalence were not established. | No reciprocal arithmetic changed and no new numerical-accuracy proof supplied. Full-suite passage is regression evidence only. |
| I6 | **Deferred independent derivation.** A new `fmlow` derivation was outside this pass's scope. | No `fmlow` behavior changed; no new complete bit-level derivation claimed. |
| I7 | **Documentation contradictions corrected; hardware limitation retained.** Current routing and four-input checks are visible at `Sources/DualOperations.swift:25–58,121–128`; PRM §7.4.1 supports checking resolved arithmetic inputs. | Corrected the false register-only comment. `Documentation/Specification-rewrite.md:3–22` separates history from the present table-shaped representation. The source header retains the masked-result T-history limitation (`Sources/DualOperations.swift:16–20`); no claim of full exception fidelity. Focused and full tests passed. |
| I8 | **Evidence-chain qualifications corrected, provenance unresolved.** A source-derived specification and headers asserting specification-only origin do not establish an independently maintained boundary. | `Documentation/Clean-room-specification.md:3–30` qualifies the historical inventory, current count of 33 source files, test-oracle assertions and mixed requirements/policy. The original rewrite narrative remains historical. No commit-by-commit authorship or exposure reconstruction, licensing determination, or whole-repository originality certification was performed. |

## Actual regression results

The new test file and all executable production code were in place for these runs.
Subsequent edits only qualify documentation/comments and add this record. Focused
runs are recorded above; full-suite results supersede their regression coverage.

| Invocation | Actual result |
|---|---|
| `swift test` | 307 tests in 52 suites passed; reported test duration 68.047 seconds. |
| `swift test -c release` | 307 tests in 52 suites passed; reported test duration 7.306 seconds. |
| `i860Xp_MATRIX=1 swift test --package-path ../MacXT -c release --filter i860BootMatrix` | Four cases passed; reported test duration 58.234 seconds. |

| Guest case | First `File Viewer`, device seconds | Result |
|---|---:|---|
| NeXTSTEP 3.3, MegaPixel | 60 | Passed |
| NeXTSTEP 3.3, NeXTdimension | 80 | Passed |
| OPENSTEP 4.2, MegaPixel | 140 | Passed |
| OPENSTEP 4.2, NeXTdimension | 140 | Passed |

MacXT integration HEAD was `554a71bf791a558e1ec005715660bde2031294cf`; an untracked
`Tests/MacXTTests/ROMSoundTests.swift` was present and was not opened or modified.
The integration checkout therefore was not pristine. Its dimension package uses the
local i860Xp dependency (`MacXT/Packages/MacXTDimension/Package.swift:15`). The matrix
uses disk copies and the default disk/ROM paths and 200/300-device-second limits
(`MacXT/Tests/MacXTTests/i860XpBootMatrixTests.swift:40–75`); no override except
`i860Xp_MATRIX=1` was supplied. Media hashes were not captured. These are reproducible
invocations, not a fully hermetic archived test environment.

Per-file builds succeeded. Builds emitted warnings about redundant `@usableFromInline`
on `@inlinable` methods at `Sources/Rounding.swift:25,38`; no unrelated cleanup was made.
Raw full-run logs are `full-debug.log`, `full-release.log`, and `guest-matrix.log` in
the temporary directory named above. Successful tests support compatibility of these
changes, not authorship, electrical wiring, or a claim that all ISA behavior is correct.
