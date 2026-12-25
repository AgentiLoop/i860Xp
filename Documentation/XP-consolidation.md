# XP consolidation

## Result and compatibility boundary

The public model enum has one case, `.n11`. Deprecated `.n10` is an alias
returning `.n11`, not an XR implementation (`Sources/Model.swift:20–32`).
Reset defaults to XP and preserves the trace configuration
(`Sources/ProcessorReset.swift:16–25`). Legacy spellings are retained for
source/configuration compatibility; removing XR does not mean deleting every
historical mention of XR.

MacXT normalizes both CLI spellings to XP and maps either saved model choice to
XP (`../MacXT/Packages/MacXTCore/Sources/MacXTCore/EmulatorSession.swift:327–329,
388`). Its System Info label is unconditionally XP
(`../MacXT/Packages/MacXTCore/Sources/MacXTCore/SystemInfo.swift:35–38`).

## Host scheduling

MacXT assigns the NeXTdimension instruction budget from its host CPU frequency
selection (`../MacXT/Packages/MacXTMachine/Sources/MacXTMachine/NeXTBus.swift:218`).
The selection is defined at lines 299–303 of that file:

| Host CPU | Non-Turbo | Turbo |
|---|---:|---:|
| 68040 | 25 | 33 |
| 68060 | 50 | 66 |

The XP budget is instructions per emulated microsecond, labeled MHz equivalent;
this is not a cycle-accurate hardware timing model. `N10Clock.fit` resets the
processor without replacing the board's configured rate. Legacy model-only
clock queries retain the standalone 50 MHz default
(`../MacXT/Packages/MacXTPlus/N10Clock/Sources/N10Clock/N10Clock.swift:1–20`).

## Branch regression, superseded

This consolidation made `bla` test LCC as it stood before its delay slot. Intel's pseudo-code
tests it after the slot, and the package now does too: see `Sequencing-rewrite.md`.

The existing FP stage precision, restored flags and masked-result history remain
in place (`Sources/PipelineState.swift:11–35`).

## Validation record

All listed runs passed; counts are test functions, with parameterized cases
reported separately by Swift Testing.

| Scope | Debug | Release | Local logs under `/tmp/` |
|---|---:|---:|---|
| i860Xp | 321 tests / 57 suites | 321 tests / 57 suites | `i860-xp-final-{debug,release}.log` |
| MacXT host, after final CLI/System Info cleanup | 444 tests / 14 suites | 444 tests / 14 suites | `i860-xp-host-final-{debug,release}.log` |
| MacXTMachine | 49 tests | 49 tests | `i860-xp-machine-{debug,release}.log` |
| N10ClockTests | 2 tests | 2 tests | `i860-xp-clock-final-{debug,release}.log` |

The clock tests exercise all four rates through compatibility setup, direct
board reset and requested board reset
(`../MacXT/Packages/MacXTPlus/N10Clock/Tests/N10ClockTests/N10ClockTests.swift:7–31`).
Temporary logs are local validation artifacts, not tracked repository files.

## Limits

No fresh four-configuration NeXTSTEP/OPENSTEP boot matrix was run. Passing these
regressions is not proof of full hardware equivalence. See `Headless-boot-matrix.md` for the guest boot procedure.
