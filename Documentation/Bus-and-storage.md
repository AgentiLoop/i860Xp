# The bus and the state tables

Two files in this package describe nothing the manual describes. They are worth
a note because a reader coming from the manual will look for them in it and not
find them.

## `Bus.swift` — what the processor is plugged into

A six-method protocol: byte, word and long reads and writes, one more read for
the boot ROM, and two signals. It is this package's own design; the manual has
nothing to say about a Swift protocol.

What it does carry from the manual is where the byte-order rule is applied. The
rule itself is page 3-5:

> Normally (i.e. when BE is clear) the i860 microprocessor operates in little
> endian mode, in which the addressed byte is the low-order byte. When BE is set
> (big endian mode), the low-order three bits of all load and store addresses
> are complemented, then masked to the appropriate boundary for alignment.

The core presents an MSB-first adapter contract: `longRead(at: a)` is the long
whose most significant byte is byte `a`. The address rules described here are
board-adapter conventions; this review has not independently established the
physical NeXTdimension wiring. In that contract `wordAddress` selects the upper
word of a 64-bit operand first, and page-table entries use `address ^ 4`.
The processor byte-order rule alone does not prove this complete mapping.

Three further statements in the protocol, each from a different place:

* `readBootByte` exists because of page 3-7: "when CS8 (Code Size 8-Bit) is set,
  instruction cache misses are processed as 8-bit bus cycles". Eight of them
  make one pair. Which ROM byte answers which address is the board's wiring, not
  the manual's.
* `interruptRequest` is the INT pin. "INT (Interrupt) is the value of the INT
  input pin" (page 3-5), and section 7.7 turns it into the interrupt trap while
  IM is set.
* Accesses cannot fail. The i860 has no bus-error trap: section 7.6 lists the
  four causes of a data-access fault and none of them is the bus. An unmapped
  read answers zero.

`needsAttention` is a host convenience with no counterpart in hardware: it lets
a machine stop the core at the end of a cycle, for a reset the board asked for.

## `Storage.swift` — where the state lives

`Four`, `Eight` and `Table` exist for one reason: so that a register file is a
fixed-size field inside the processor's own structure, and reading one register
is a load at an offset from it — no reference to follow, no bounds check, and
nothing copied. A Swift array would cost the reference and the check; a SIMD
vector indexed by a variable is copied to the stack whole on every access.

The only part of the file that is the manual's is the numbering of the control
registers — fir 0, psr 1, dirbase 2, db 3, fsr 4, epsr 5, as `ld.c` and `st.c`
encode them, with six and seven not registers at all. `ControlRegisters` is a
struct of six named fields with a switch over the index, so that `c[1]` in the
core compiles to the `psr` field and not to a lookup.

`InstructionPair` is one line of the instruction cache: the pair at an address
that is a multiple of eight, which is both the unit a fetch works in and the
unit dual-instruction mode executes. An address of all ones means the line holds
nothing. The cache is not architectural — ITI in dirbase empties it, as page 3-6
requires, and that is the only promise it makes.

## Historical second-pass record and its limits

The earlier second pass reported that no implementation change was needed after
checking processor-manual citations and emulator behavior. That historical conclusion
was not a complete derivation of the physical board interface.

Round-trip tests and successful guest boots can constrain an adapter convention, but
cannot by themselves prove its electrical wiring or independent origin. A test fixture
can encode the same assumption as the implementation. MacXT's
`Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md` §4.13 labels the lane table
**[compat]**, states that no board document is held, and cites this package's own
specification and tests. It is a compatibility description, not an independent
manufacturer source for the mapping.

Intel hardware reference 240330-002 §3.3.5, printed p. 3-19, establishes that CS8
instruction bytes transfer on D7..D0 and that BE2#..BE0# provide A2..A0. It does not
establish the complete NeXTdimension ROM-address and normal-fetch adapter mapping.
See `Independent-evidence-review.md`, I3, for the reviewed evidence and open gap.
No lane behavior was changed on the strength of circular documentation.
