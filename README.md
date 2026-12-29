# i860Xp

## License and attribution

**MacXT is based on Previous NeXT Emulator.** This package is part of the
MacXT project and is distributed under **GPL-2.0-or-later**; see [LICENSE](LICENSE).
Previous is by Andreas Grabher, Simon Schubiger, Gilles Fétis and its contributors.
See [Previous](https://previous.nextcommunity.net/) and its
[source](https://sourceforge.net/projects/previous/).

The separate M68K package retains its existing MIT license and is not relicensed.
Existing third-party copyright and license notices remain applicable.
No NeXT ROM or operating-system license is granted by this project.

An Intel i860 XP (N11) processor emulator written in Swift, with integer,
floating-point and graphics instructions, XP caches and paging, and native
AArch64 integer/branch traces on Apple silicon.

The `i860Xp` Swift package provides the processor core, not a complete machine.
A host supplies its memory map through `i860XpBus` and runs the processor with
an instruction budget. MacXT uses it for its NeXTdimension board.

**XP is the only execution model.** Host scheduling supports 25/33/50/66 MHz-equivalent
rates in MacXT; these are instruction budgets, not cycle-accurate hardware timing.

## Requirements

Swift 6 (tools version 6.0), macOS 13 or later.

## Installation

Add the public repository to your Swift package dependencies:

```swift
.package(url: "https://github.com/AgentiLoop/i860Xp.git", branch: "main")
```

Then add the library product to your target's dependencies:

```swift
.product(name: "i860Xp", package: "i860Xp")
```

Import `i860Xp`, implement `i860XpBus` for your machine's memory and device map,
create an `i860Xp()` value, and call `reset()` before running instructions.
The bus contract is defined in `Sources/Bus.swift`; the processor interface is
in `Sources/Core.swift`.

To build and test a standalone checkout:

```sh
git clone https://github.com/AgentiLoop/i860Xp.git
cd i860Xp
swift build
swift test
swift test -c release
```

## XP-only compatibility

`i860Xp()` and `i860Xp(model: .n11)` construct the same XP processor. Call `reset()`
before execution. Public construction and reset no longer select an XR core.
`i860XpModel` has one case, `.n11`; the deprecated `.n10` spelling is a source-
compatibility alias for `.n11`, not another processor.

The public register, bus, reset, execution, debugger-fetch and state-comparison
interfaces remain available. XP control registers (`bear`, `ccr`, `p0`–`p3`),
I/O escapes, quad pipelined loads, large pages and trap markers do not require
opting into a second model. See `Sources/Core.swift`, `Sources/Model.swift` and
`Documentation/N11-model.md`.

## Host clock mapping

The core accepts instruction budgets, not a hardware clock. MacXT configures
its NeXTdimension scheduler from the host CPU and Turbo selection:

| Host CPU | Non-Turbo | Turbo |
|---|---:|---:|
| 68040 | 25 MHz equivalent | 33 MHz equivalent |
| 68060 | 50 MHz equivalent | 66 MHz equivalent |

These numbers are instructions per emulated microsecond for the XP scheduler;
they are **not cycle-accurate i860 timing** or measured execution speed.
MacXT's `NeXTBus` sets the rate at board creation. `N10Clock.fit` preserves it,
as do board and machine resets. Standalone `Dimension`/legacy model-only clock
callers retain their 50 MHz default when no host configuration is supplied.

The host regression `xpClockMatchesHostCPUAndSurvivesReset` checks all four
configurations, including actual instruction counts over two microseconds
before and after reset. GUI setup, menus and System Info display XP rather than
an XR/XP choice. Old saved choices remain accepted and normalize to XP.

## Execution and storage

* Integer, memory, control-transfer, floating-point and graphics instruction
  units remain separate implementation files.
* The XP instruction cache is 16 KB: 128 sets of four 32-byte lines.
  Each line carries a virtual lookup tag and a physical snoop tag.
* The data cache is 16 KB: four ways, 128 sets, 32-byte lines. Read allocation
  requires the page attributes and the board's `cacheable(at:)` response to
  permit it. The default bus response is false; stores do not allocate on a miss.
* The bus presents most-significant-byte-first words. The core applies its
  byte-order lane convention; CS8 fetches assemble instructions from boot bytes.
  See `Documentation/Independent-evidence-review.md` for wiring-evidence limits.
* The floating-point implementation retains pipeline precision/history and
  software-restored per-stage status.

## Native traces

On Apple silicon, `cpu.compilesTraces` enables native AArch64 integer/branch
traces. Supported floating-point and memory words inside a trace are serviced
through interpreter callbacks, preserving the interpreter's state handling.
It is not a native floating-point compiler. Set `compilesTraces = false` for the
plain interpreter. The setting survives reset.

Earlier native-FP speedup figures do not describe this callback implementation.
Use the opt-in benchmarks in `Tests/BenchmarkTests.swift` to measure the current
build rather than treating historical measurements as guarantees.

## Sequencing and traps

One instruction, or one pair in dual-instruction mode, is the unit of execution. Trap entry and
return, delay slots and pipeline status follow Intel's manuals; `Documentation/Sequencing-rewrite.md`
lists the rules, the sources and the choices the manuals leave open.

## Validation

Run `swift test` and `swift test -c release` from this package. The latest results, including
the guest boots of `Documentation/Headless-boot-matrix.md`, are in `Documentation/Sequencing-rewrite.md`.

## Limitations and evidence

Instruction scheduling completes execution units rather than reproducing hardware
cycle counts. Cache replacement and adapter byte-lane conventions include explicit
emulator policies. Passing interpreter/trace regressions establishes agreement on
the tested programs, not universal hardware equivalence.

The source comments cite Intel's programmer reference manuals and the XP data book.
The documents in `Documentation/` include historical XR/N11 comparisons and research
notes; those comparisons do not imply that an XR execution mode remains available.

| Document | Coverage |
|---|---|
| `Sequencing-rewrite.md` | Execution units, modes, traps, delay slots, pipeline status |
| `Processor-core.md` | Reset, traps, paging, fetch and byte order |
| `Core-unit-instructions.md` | Core instructions and control registers |
| `Floating-point-unit.md` | Pipelines, dual operations, graphics and exceptions |
| `N11-model.md` | XP-specific rules and research |
| `Verification.md` | Test methodology and manual examples |
| `XP-consolidation.md` | Consolidation decisions and validation scope |
| `Headless-boot-matrix.md` | Guest boot validation procedure |

## Licence

i860Xp is by **Todd Bruss**, released under the GPL-2.0-or-later License; see `LICENSE` and `NOTICE`.
