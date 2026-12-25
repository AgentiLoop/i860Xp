# The core unit, from Appendix A

`Sources/Instructions.swift` holds the decode; `IntegerInstructions.swift`,
`ControlTransfers.swift`, `ControlInstructions.swift` and `MemoryInstructions.swift`
hold every instruction that is not the floating-point unit's. Each one is written as Appendix A of
that is not the floating-point unit's. Each one is written as Appendix A of
`240329-003` defines it, and the comment beside it quotes the definition.

## Operands

Appendix A names them `leftOperand`, `rightOperand` and `idest`. A REG-format instruction
takes `leftOperand` either from a register or from the 16-bit constant in the low half
of the word; bit 26 chooses, and the constant is sign-extended for the
arithmetic and addressing instructions, zero-extended for the logical ones. The
file's `leftOperand(_:)` and `rightOperand(_:)` are those two names.

## The flag rules, which are the part worth quoting

Four instructions write OF in the epsr and CC in the psr, and no two of them do
it the same way:

| instruction | the manual |
|---|---|
| `addu` | `OF ← bit 31 carry`, `CC ← bit 31 carry` |
| `subu` | `OF ← NOT (bit 31 carry)`, `CC ← bit 31 carry`, i.e. CC set if rightOperand ≤ leftOperand (unsigned) |
| `adds` | `OF ← (bit 31 carry ≠ bit 30 carry)`, CC set if rightOperand < −leftOperand (signed) |
| `subs` | `OF ← (bit 31 carry ≠ bit 30 carry)`, CC set if rightOperand > leftOperand (signed) |

The two signed comparisons are made in 64 bits in the code, because negating
`leftOperand` in 32 bits overflows at the one value where it matters.

The logical instructions are the simple case: each sets CC from whether the
result is zero, and none touches OF.

## The shifts

Only `shr` records anything: "SC (in psr) ← leftOperand". Only `shrd` reads it back:
"idest ← low-order 32 bits of leftOperand:rightOperand shifted right by SC bits". `shl` and
`shra` neither write nor read it. SC is psr bits 21…17.

## The branches

Appendix A separates them by whether they have a delay slot:

* `br`, `call`, `bri`, `calli` and `bla` all "execute one more sequential
  instruction" before control moves;
* `bc` and `bnc` have none — the next instruction is either the target or the
  one after;
* `bc.t` and `bnc.t` have one that runs **only when the branch is taken**;
  not taken, they "skip next sequential instruction".

Three details in the definitions that the code would otherwise get wrong:

* `call` and `calli` set "r1 ← address of next sequential instruction + 4 (or + 8 in
  dual mode)", the instruction *after* the delay slot, and do so before the slot runs.
* `bri` and `calli`: "the original contents of leftOperand is used even if the next
  instruction modifies leftOperand" — so the target register is read before the delay
  slot runs, and so are the trap bits `bri` tests.
* `bla` computes its new LCC first, adds the operands into rightOperand, runs the delay
  slot, branches on LCC as it then stands (an earlier `bla` left it, unless the slot
  wrote psr), and only then installs the new one: "LCC-temp set if rightOperand ≥ −leftOperand (signed) … IF LCC THEN LCC ←
  LCC-temp, continue execution at brx(sbroff)".

## Memory

`ld.x` is "idest ← mem.x (leftOperand + rightOperand)" and `st.x` is "mem.x (rightOperand + #const)
← isrc1ni" — note that a store's constant is the split one and its value always
a register.

### How much of an immediate offset survives

Not as much as one would guess, and not the operand's width. Appendix B states
it twice, once for each group of instructions:

* **page B-2, ld and st** — "when src1 is immediate and bit 28 is set, bit zero
  of the immediate value is forced to zero". Bit 28 is the bit that separates
  the byte form from the other two, so a byte access forces nothing at all, and
  a 32-bit access forces **only bit zero**: `ld.l` with an offset of 0x43 reads
  address 0x42, not 0x40.
* **page B-3, fld, fst, pfld, pst and flush** — "bits zero and one of the
  immediate value are forced to zero to maintain alignment. When bit one of the
  immediate value is clear, bit two is also forced to zero". Bit one of the
  immediate is the instruction's own bit one, which the size table on the same
  page leaves clear for the 64-bit and 128-bit operands. So a 128-bit access
  forces bits two to zero but **keeps bit three**: `fld.q` with an offset of
  0x4C reads address 0x48, eight bytes off a sixteen-byte boundary.

Both of those addresses are misaligned, and section 7.6 traps them. That is the
division of labour: the encoding rules say which bits reach the adder, and the
alignment rule says what happens to the result. Masking an offset to its
operand's width — which this file did until it was reopened — quietly produces
an aligned address the hardware never forms, and the trap never fires.

`AddressOffsetTests` observes the address each form produces through the data
breakpoint, which compares addresses and so is not confused by byte order.

`pst.d` is "pixels enabled by PM in mem.d (rightOperand + #const) ← fdest" followed by
"shift PM right by 8/pixel size (in bytes) bits". PS in the psr gives the pixel
size, and each PM bit stands for one pixel: one byte of the operand at eight
bits a pixel, two at sixteen, four at thirty-two.

`flush` is "replace the block in data cache that has address (#const + rightOperand)".
It writes back the block dirbase RB names in the set the address selects and
invalidates it (Sources/DataCache.swift); section 5.13 has two more rules: "in user mode, execution of flush
is suppressed; use it only in supervisor mode", which this file now honours, and
"the address #const + rightOperand must be aligned on a 16-byte boundary", which is the
programmer's responsibility and not something the processor forces.

## What a second pass found: Table 5-1

Section 5.12 says plainly what this file was not doing:

> Some registers or parts of registers are write-protected when the U-bit in the
> psr is set. A store to those registers or bits is ignored when the i860
> microprocessor is in user mode.

Table 5-1 then names them:

| register | code | user-mode write-protected |
|---|---|---|
| `fir` | 0 | cannot be written by `st.c` at all |
| `psr` | 1 | the listed bits only |
| `dirbase` | 2 | **yes** |
| `db` | 3 | **yes** (see below) |
| `fsr` | 4 | no |
| `epsr` | 5 | **yes** |

Three of those were not honoured. A user-mode `st.c` could write `dirbase` —
turning address translation off, or flushing the caches — and `db`, and could
change everything in the `epsr` except the part this core already held fixed.
All three stores are now ignored in user mode, which is what "is ignored" means.

The psr's own footnote is more precise than "yes": "only the psr bits BR, BW,
PIM, IM, PU, U, IT, IN, IAT, DAT, FT, DS, DIM, and KNF are write-protected" —
bits 0, 1 and 4 to 15, which is the `0xFFF3` this file already used, and which
leaves CC, LCC and everything above bit 15 writable from user mode. The epsr's
footnote adds that "the processor type, stepping number, and cache size cannot
be changed from either user or supervisor level".

### The db row had to be measured — and was later confirmed

The May 1991 edition prints the same table as its Table 7-1, and its row reads
"db (Data Breakpoint) 3 Yes". The measurement below agreed with it before the
second source was consulted.

### How it was measured

The db row's protection cell is damaged in the scan: the PDF's text layer reads
`,I,t:::~` where the other rows read `Yes` or `No`. It was settled the way the
register figures were — by geometry. Rendered at 600 dpi, the cell's ink spans
x 31…140 against 30…138 for the `Yes` of `dirbase` and 36…116 for the `No` of
`fsr`: the same width as `Yes`, 24 pixels wider than `No`, and starting at the
same x as the `Y` of the rows above and below it. The glyphs are broken, the
extent is not.

## Three rules this pass checked and found already right

* **Shift counts** — section 5.8: "shift counts are taken modulo 32". Swift's
  masking shift operators do exactly that, and SC is a five-bit field, so `shl`,
  `shr`, `shra` and `shrd` were already correct.
* **`fld` and the load pipe** — section 5.4: "the fld instruction does not
  advance the load pipeline and does not interact with outstanding pfld
  instructions". It does not here either.
* **`intovr`** — section 5.9: "generates an instruction trap if the OF bit
  (overflow flag) of epsr is set", and says nothing about clearing OF, which
  this core also does not do.

Section 5.4's programming notes also settle a point about the size field: "**a pfld cannot load a 128-bit operand**". The size field can encode
one, because it is shared with `fld`, `fst`, `pst` and `flush`; no assembler
emits it for a `pfld` and the manual gives no behaviour for it. This core reads
the field and treats the operand as single precision, which is as good a guess
as any — the point is that nothing valid reaches it.

## The control registers

`ld.c` is "idest ← csrc2" and `st.c` is "csrc2 ← isrc1ni", with the bits each
register will not take from software:

* **psr** — in user mode the fields below bit 16 are the supervisor's: "when at
  user level, st.c to certain control registers is ignored" (section 4.2.4.6).
* **dirbase** — "ITI … when set in the value that is loaded into dirbase, causes
  the instruction cache and address-translation cache (TLB) to be flushed. The
  ITI bit does not remain set in dirbase."
* **fsr** — the result-status bits belong to the unit, not to software.
* **epsr** — the processor type, the stepping number, DCS and INT are read-only;
  user mode may not change IL, WP or BE either.
* **fir** is read-only. The first `ld.c fir` after a trap gives the trapped
  address and any later one gives the address of the `ld.c` itself, which is why
  section 7.2.2 says "the trap handler must execute ld.c fir, leftOperand once for
  each trap".

## The core escape is five bits wide

Opcode 0x13 is the escape for the core unit, and page B-5 gives its own opcode
as the five bits 4…0:

| bits 4…0 | instruction |
|---|---|
| 00001 | `lock` |
| 00010 | `calli` |
| 00100 | `intovr` |
| 00111 | `unlock` |
| everything else, including `01xxx`, `10xxx`, `11xxx` | reserved |

This file decoded three of those bits until it was reopened, so a word such as
`0b01001` — lock's low three bits with reserved bits above them — executed as
`lock` rather than trapping. It now masks all five, and a reserved encoding
takes the same trap as any word that is not an instruction: IT set in the psr,
which is what Appendix A gives for `trap` itself.

`CoreEscapeTests` walks all thirty-two values and expects the four real ones to
work and the other twenty-eight to trap.

### lock and unlock

Section 5.14 gives them in full, and the sequence they open outlasts the bit
they set:

> lock — Set BL in dirbase. The next load or store that misses the cache locks
> that location … External interrupts are disabled from the first instruction
> after the lock until the location is unlocked.
> unlock — Clear BL in dirbase. The next load or store unlocks the location
> (regardless of whether it hits in the cache). Interrupts are enabled.

So there are three states, not two: outside a sequence, inside one, and the
short span after `unlock` before the load or store that really ends it. The
rules that matter follow the *sequence*, not the register — interrupts held
off, the accessed bit faulting rather than being written, and IL set if a trap
intervenes: "if a trap occurs after a lock instruction but before the load or
store that follows the corresponding unlock, the processor clears BL and sets
the IL (interlock) bit of epsr. This is likely to happen, for example, during
TLB miss processing, when the A-bit of the page table entry is not set."

Two more rules from the same section, both small and both easy to get wrong by
omission: "if the processor encounters another lock instruction before
unlocking the bus or an unlock with no preceeding lock, that instruction is
ignored."

### The watchdog, and the one invented number

> If, following a lock instruction, the processor does not encounter a load or
> store following an unlock instruction by the time it has executed 30-33
> instructions, it triggers an instruction fault. In such a case, the trap
> handler will find both IL and IT set.

A range, not a number — the only place in this package where the manual leaves
a value open. The same section tells software that "the interlocked sequence
must not branch outside of the 30 sequential instructions following the lock",
so thirty is what a program may rely on and thirty-three is the far end of what
the hardware allows. This core counts to **thirty-three**: the choice that never
faults a sequence the manual permits. It is written down here because it is a
choice and not a reading.

The fault is taken where the count runs out rather than left for an instruction
to notice, as the interrupt is — no instruction asked for it. "The instruction
pointed to by fir may or may not have been executed", so the address the cycle
ended at serves.

## Every access carries its width

Section 7.6's four causes of a data-access fault include "the address stored in
the db (data breakpoint) register is equal to one of the addresses spanned by
the operand", and section 3.5 says the comparison ignores as many low bits of
the address as the operand is wide. So each instruction here tells
`dataAddress` how wide its operand is: one, two or four bytes for `ld.x` and
`st.x`, four, eight or sixteen for `fld`, `fst` and `pfld`, and eight for
`pst.d`, which writes the eight bytes of a double however few of them the pixel
mask enables. `i860Xp.breaksOn` does the comparison.

The same width answers the other cause these instructions can raise: "if the
operand is misaligned, a data-access trap results", in the Traps paragraph under
`ld.x` and `st.x`. All four of section 7.6's causes are now modelled.
