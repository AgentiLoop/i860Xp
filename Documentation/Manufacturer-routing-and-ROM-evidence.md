# Manufacturer routing and local ROM evidence

## Scope and sources

This continues the validation recorded at `74d0052`. It uses only the already-local
Intel scans, the local firmware image, and i860Xp source/tests. No network research
was performed.
Existing i860Xp source/tests were visible, so this is not an unexposed clean-room
certification or a claim of 100% repository-wide originality.

Manufacturer sources:

- Intel 240329-003, Table 6-2, printed 6-17 / one-based PDF 105; surrounding §6.5,
  printed 6-14–6-16 / PDF 102–104. Scan SHA-256:
  `e13bfac70b4aa727d9f0938455b1ed109d302980a42090ef9f88f5309b95c8e6`.
- Intel 240330-002 §3.3.5, printed 3-19 / PDF 71. Scan SHA-256:
  `f23e990a3fc592e0f2a1a4753d2f73e9529f18b657f1993dca33041985889f8f`.
- PRM §5.10, printed 5-14 / PDF 76 (logical operations); §5.11, printed
  5-16–5-19 / PDF 78–81 (branches); §5.12, printed 5-20 / PDF 82
  (control registers); Appendix B, printed B-1–B-8 / PDF 211–218
  (selected format/encoding pages). OCR does not recover all diagram bit labels.

## I1: complete routing transcription

The earlier cell extraction, repeated-cell OCR and two-resolution row crops were
reconciled against the same local table scan. Repetition places four copies of an
isolated cell on white padding to help Vision recognize short labels. Missing OCR
output was not treated as an empty table cell. PFMAM row 12's KI selector was
recovered both by repeated-cell OCR and by row crops at two vertical offsets;
row 6's KI selectors in both families were recovered at 4800-pixel render width.
PFAM row 15's T comes from the earlier isolated-cell extraction; the later row
crop did not recognize that short label. These are OCR readings of one scan,
not agreement between independent editions or a physical-chip measurement.

The complete operand/load transcription follows. S1/S2 denote source registers;
A/M denote the respective pipeline's retiring result. K names the register loaded
from S1, or '-' for no load. T=Y loads the retiring multiplier result. Operand
reads precede writes and pipeline advancement (§6.5). The table footnote selects
KR or KI for K-load according to multiplier operand 1.

| Family | DPC | M1 | M2 | A1 | A2 | T load | K load |
|---|---:|---|---|---|---|---|---|
| PFAM/PFSM | 0 | KR | S2 | S1 | M | N | - |
| PFAM/PFSM | 1 | KR | S2 | T | M | N | KR |
| PFAM/PFSM | 2 | KR | S2 | S1 | A | Y | - |
| PFAM/PFSM | 3 | KR | S2 | T | A | Y | KR |
| PFAM/PFSM | 4 | KI | S2 | S1 | M | N | - |
| PFAM/PFSM | 5 | KI | S2 | T | M | N | KI |
| PFAM/PFSM | 6 | KI | S2 | S1 | A | Y | - |
| PFAM/PFSM | 7 | KI | S2 | T | A | Y | KI |
| PFAM/PFSM | 8 | KR | A | S1 | S2 | Y | - |
| PFAM/PFSM | 9 | S1 | S2 | A | M | N | - |
| PFAM/PFSM | 10 | KR | A | S1 | S2 | N | - |
| PFAM/PFSM | 11 | S1 | S2 | T | A | Y | - |
| PFAM/PFSM | 12 | KI | A | S1 | S2 | Y | - |
| PFAM/PFSM | 13 | S1 | S2 | T | M | N | - |
| PFAM/PFSM | 14 | KI | A | S1 | S2 | N | - |
| PFAM/PFSM | 15 | S1 | S2 | T | A | N | - |
| PFMAM/PFMSM | 0 | KR | S2 | S1 | M | N | - |
| PFMAM/PFMSM | 1 | KR | S2 | T | M | N | KR |
| PFMAM/PFMSM | 2 | KR | S2 | S1 | M | Y | - |
| PFMAM/PFMSM | 3 | KR | S2 | T | M | Y | KR |
| PFMAM/PFMSM | 4 | KI | S2 | S1 | M | N | - |
| PFMAM/PFMSM | 5 | KI | S2 | T | M | N | KI |
| PFMAM/PFMSM | 6 | KI | S2 | S1 | M | Y | - |
| PFMAM/PFMSM | 7 | KI | S2 | T | M | Y | KI |
| PFMAM/PFMSM | 8 | KR | M | S1 | S2 | Y | - |
| PFMAM/PFMSM | 9 | S1 | S2 | M | M | N | - |
| PFMAM/PFMSM | 10 | KR | M | S1 | S2 | N | - |
| PFMAM/PFMSM | 11 | S1 | S2 | T | M | Y | - |
| PFMAM/PFMSM | 12 | KI | M | S1 | S2 | Y | - |
| PFMAM/PFMSM | 13 | S1 | S2 | T | M | N | - |
| PFMAM/PFMSM | 14 | KI | M | S1 | S2 | N | - |
| PFMAM/PFMSM | 15 | reserved | | | | | |

All defined rows agree with the separate production selectors and holding-register
writes (`Sources/DualOperations.swift:40–69,90–100`). No routing correction is
justified. Reserved PFMAM/PFMSM DPC 15 remains an explicit compatibility extension
at lines 70–71, not a manufacturer requirement.

`Tests/ManufacturerRoutingEvidenceTests.swift:8–44` records numeric outcomes rather
than calling a selector or reading the existing routing test tables. Inputs are
S1=2, S2=3, KR=5, KI=7, T=11, M=13, A=17; all 31 defined rows check product,
sum/difference, destination and holding registers (`:46–80`). The parameterized
test covers 62 row/precision cases, each with addition and subtraction: 124
executions. It passed. Commit `cd23300`.

This closes the unreadable-cell routing/load review, not every precision/bypass or
exception-timing question. These new numeric vectors exercise .ss and .dd without
source/destination aliasing; existing tests cover additional cases, but their
expectations were not substituted for the manufacturer transcription.

Temporary recovery artifacts: `/tmp/i860-independent-manuals/` contains
`replacement-table-cells.txt`, `repeated-cells.swift`, `repeated-cells.txt`,
`remaining-rows.swift`, `remaining-rows.txt` and `table-6-2.txt`. They are not a
permanent archive; the transcription and numeric regressions are committed.

## I3: independently inspected firmware encoding

The local file `~/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin` has
131072 bytes and SHA-256
`c4d8328b5a39ce3a807319305cf66349e5cb7617abdfc9d8559c6d9eb727faba`.
Its historical acquisition/dump process was not authenticated in this task.
Direct binary reads yielded:

| File offset | Bytes in file order | Little-endian word / interpretation |
|---|---|---|
| 0x1FF00–0x1FF1F | eight repetitions of `00 00 00 A0` | `A0000000`, shl r0,r0,r0 |
| 0x1FF20 | `3F 80 FF 6B` | `6BFF803F`, delayed relative branch, displacement -32705 |
| 0x1FF24 | `00 00 00 A0` | delay instruction |
| 0x154 | `FE FF 10 EC` | `EC10FFFE`, orh 0xFFFE,r0,r16 |
| 0x158 | `68 01 10 E6` | `E6100168`, or 0x0168,r16,r16 |

Assuming this 128 KiB image occupies the top 128 KiB of the address space, the
manufacturer reset address FFFFFF00 corresponds to file offset 1FF00. The branch
calculation is FFFFFF24 + 4*(-32705) = FFFE0020, within that image. Independently,
the two logical instructions construct FFFE0168, an address in the same image.
These mutually consistent relationships support little-endian firmware words and
the assumed high-address placement for this file; they do not establish the
physical ROM socket/address wiring or the original dump process.

`Tests/ROMFetchEvidenceTests.swift:8–24` executes the reset excerpt through the CS8
fetch path and checks the independently calculated target and ten issued words.
Lines 27–43 check raw fetch words and the address construction; the following
instruction is replaced with a no-op before cache fill to isolate the excerpt.
The tests use short literal ROM excerpts, not assembler-generated round trips.
Both passed; commit `8604cbf`.

This is new independent firmware-byte evidence for CS8. It does **not** independently
derive the adapter's normal-fetch longword exchange in
`Sources/InstructionFetch.swift:123–130`. The observed mode-switch neighborhood was
also inspected, but no complete ROM-to-RAM copy/mapping derivation or physical
measurement was established. Normal-fetch mapping therefore remains a documented
adapter policy supported by guest compatibility, not certified NeXTdimension wiring.
No production lane change was justified by the available evidence.

## Final regression results

All new executable tests were present at `8604cbf`. Subsequent changes record the
evidence only. Actual runs:

| Invocation | Result |
|---|---|
| `swift test` | 320 tests in 57 suites passed; 54.514 seconds |
| `swift test -c release` | 320 tests in 57 suites passed; 7.075 seconds |
| `i860Xp_MATRIX=1 swift test --package-path ../MacXT -c release --filter i860BootMatrix` | All four guest cases passed; 60.144 seconds |

Temporary logs: `closeout-debug.log`, `closeout-release.log`, `closeout-guests.log`.
The matrix's four definitions and disk-copy handling were inspected directly in
`../MacXT/Tests/MacXTTests/i860XpBootMatrixTests.swift:32–37,40–75`. No new hermetic
integration revision/media manifest is claimed. Guest passage is acceptance
evidence, not electrical mapping or provenance proof.

During test development, a nonexistent execution helper caused a compile failure;
it was replaced with the public cycle interface. The reset test initially ran nine
pair cycles instead of five, executing past its intended endpoint; it was corrected
to stop after the ten excerpt instructions. A file-edit tool then corrupted a
small replacement; the new test file was restored and successfully retested before
commit. No production workaround or relaxed expected firmware result was needed.

## Disposition

- I1 table routing/load review: complete for the 31 defined rows; no mismatch found.
- I3 CS8: independent local firmware evidence added and tested, with image placement
  and authenticity limitations stated. Normal-fetch physical mapping remains open.
- The implementation work from the earlier passes is retained; this pass adds
  executable evidence rather than a cosmetic rewrite.
- A full physical wiring certification and a 100% historical-originality guarantee
  cannot be supplied from these local materials. The numerical and exception-fidelity
  limits in `Hardware-validation-follow-up.md` remain in force.
