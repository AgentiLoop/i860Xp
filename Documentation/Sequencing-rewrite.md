# Sequencing, traps and pipeline status, rewritten from Intel's manuals

This record covers the replacement of the package's instruction-sequencing design. Part
of the earlier design in this repository contradicted the manuals. The replacement was written from the documents below.

The person or tool that wrote it had read the earlier code in this repository, so this is not
a certified clean-room implementation and makes no claim about the history of other files.

## Sources

| Short name | Document |
|---|---|
| PRM 89 | Intel 240329-003, *i860 64-Bit Microprocessor Programmer's Reference Manual*, December 1989 |
| PRM 91 | Intel 240875-001, *i860 Microprocessor Family Programmer's Reference Manual*, May 1991 |
| XP book | Intel 240874-001, *i860 XP Microprocessor Data Book*, May 1991 |

## Design

| Part | Now | Where |
|---|---|---|
| Unit of execution | One instruction in single mode, one aligned pair in dual mode (PRM 89 §6.8). The same routine runs a unit in line and in a delay slot | `Execution.swift` |
| How an instruction ended | One value: sequential, transferred, resumed, trapped, trapped in its slot | `ExecutionState.swift` |
| Dual-instruction mode | A count of the pairs §6.8 still promises. DIM and DS are read off it, and restore it | `ModeSchedule` |
| Compare beside a core instruction | The compare's CC is written when the pair ends, so a branch beside it sees the older CC and a core CC write loses (§6.8.1 rules 1 and 5) | `PairNotes` |
| KNF | Cleared when the instruction is bypassed; put back if the core half of that pair traps | `Execution.swift` |
| Address translation | Answers an address or nothing. Whoever asked raises DAT or IAT; the debugger raises nothing | `AddressTranslation.swift` |
| Result precision | One rule sets ARP, MRP and IRP after every change to a pipeline | `FloatingPointPipelines.swift` |
| Load pipeline | A stage holds one, two or four words. The operand that leaves goes to fdest at its own size, and LRP1:LRP0 then describe the new last stage (XP book Table 2.6) | `LoadPipe`, `stepLoad` |
| Compares | `pfgt` and `pfle` are one ordered compare; the R bit decides only the unordered case (PRM 91 page 8-11). The stage the manual leaves undefined is left empty | `FloatingPointAdder.swift` |
| Dual operations | Each port is selected separately, the results are judged like those of a single operation, and K and T load last from values read at the start | `DualOperations.swift` |

## Behaviour that changed

| Before | Now | Intel |
|---|---|---|
| A trap in dual mode left the mode on in the handler | The handler starts in single mode | PRM 89 §7.2 |
| DS was set by a trap on the D-bit instruction itself | Only by one on the instruction before the switch | PRM 89 §3.3, §7.2 step 6 |
| Each trap replaced fir | fir keeps its address until `ld.c fir` has read it | PRM 89 §7.2.2, PRM 91 §10.1.2 |
| A later `ld.c fir` overwrote fir | It only returns its own address | PRM 91 §7.12 |
| `call` linked r1 after its slot | `call` and `calli` link before it | PRM 91 page 7-18 |
| A trap in `calli`'s slot put the target in r1 | r1 stays linked | PRM 91 page 7-18 |
| `bri` cleared the trap bits before its slot | After it, with U and IM | PRM 91 page 7-18 |
| `bla` tested LCC as it was before the slot | After the slot | PRM 91 page 7-16 |
| Skipping or linking past a slot used the branch's mode | It uses the slot's, which differs on entry to dual mode | PRM 89 §6.8 |
| AI was lost when the autoincrement was in a delay slot | It is set | XP book §2.2.4 |
| The lock watchdog counted cycles, so up to 66 instructions | It counts instructions: 33 | PRM 89 §7.3 |
| Interrupts waited for the end of a pair in single mode | They are taken between instructions | PRM 89 §7.7 |
| A faulting `pst.d` had already shifted PM | PM shifts after the access check | PRM 89 §7.2, PRM 91 §10.1.4 |
| IRP followed only `pfiadd` and `pfisub`; scalar operations left ARP, MRP and IRP alone | All follow the last stage | PRM 89 §3.8 |
| `frcp`, `frsqr` and `fmlow` left the multiplier pipeline alone | They pass through it, as scalar operations do | PRM 89 §6.2.4 |
| A dual pair ran the companion of `trap` | It does not; `intovr`'s companion does run | PRM 91 §8.6.1 rules 5 and 6 |
| `fst` or `pst.d` reported the overflow of the instruction beside it, so the pair could never finish | The next instruction reports it | PRM 89 §7.4.2 |
| IL was lost when the access closing a locked sequence faulted in translation | It is set | PRM 91 §7.14 |
| `faddp` and `faddz` stopped carries between fields | They add "exactly as fiadd.dd does - in one 64-bit operation" | PRM 91 pages 8-32, 8-34 |
| The instruction cache filled 8 bytes, 512 sets | It fills 32-byte lines, 128 sets, and holds a physical line once | XP book §3.2, Figure 3.5 |
| `pfmam` and `pfmsm` with reserved DPC 15 gave a made-up result | They trap, like the other reserved encodings here | PRM 89 Table 6-2 (reserved) |
| Dual operations never reported a result that was only inexact | They do, when TI is set | PRM 91 page 10-10 |
| A compare read a source register that was also its fdest | It takes the value being stored there | PRM 91 page 8-3 |
| f1 as fdest was forwarded to an operand | It reads as zero | PRM 89 §3.2 |

`ManualSequencingTests`, `DualInstructionModeTests`, `ShadowRewriteTests` and
`ExecutionStateTests` check these. Tests that expected the earlier behaviour were changed to
the manual's rule, not to the code's output.

## Choices the manuals leave open

* **bla.** The pseudo-code tests LCC after "Execute one more sequential instruction". Neither
  manual says in words what a slot that writes LCC does, so this is the literal reading.
* **Watchdog.** The manuals give 30-33 instructions; 33 is used.
* **pst.d with PS = 3** is undefined. It is taken as one 8-byte pixel.
* **Reserved encodings**, DPC 15 of `pfmam` and `pfmsm` among them, take the instruction trap.
  The manuals only call them reserved.
* **fxfr beside a branch that reads its destination.** PRM 89 §6.8.1 rule 4 gives the branch the
  old value. PRM 91 drops the rule. The branch gets the new value here.
* **fir after RESET** is undefined until read; the first trap is allowed to set it.
* **Batching.** `run` may issue two cached register-only instructions without looking at the
  INT pin or the host between them, as neither can have changed.
* **Code and KEN#.** The board is not asked whether code may be cached, so CS8 and uncached
  boards also fill whole lines. The wanted pair is read first.

## Encodings

The XP escape codes are in Table 10.5 of the XP book, their operand size (instruction bits 10
and 9) in its section 10 and Figure 10.2. Table 10.8 there is a second printing of the
dual-operation routing in PRM 89 Table 6-2.

## Validation

December 25, 2026, on Apple silicon:

| Run | Result |
|---|---|
| `swift test` | 344 tests in 58 suites passed |
| `swift test -c release` | 344 tests in 58 suites passed |
| Guest boots (`Headless-boot-matrix.md`) | NeXTSTEP 3.3 and OPENSTEP 4.2, each on the MegaPixel Display and the NeXTdimension: all four passed |
| MacXT's `MacXTDimension` package, release | 28 tests passed |

These show agreement on what was run, not equivalence to the chip.
