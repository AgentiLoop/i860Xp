# The four-way headless boot check

Every change to a file of this package has to leave four machines booting to the
Workspace. Nobody watches a screen to decide that: one command boots all four
and reads the text off the guest's own display.

```sh
cd ../MacXT
i860Xp_MATRIX=1 swift test -c release --filter i860BootMatrix
```

| case | disk | display the text is read from |
|---|---|---|
| 3.3 MegaPixel | `boot/nextstep33-hd.img` | the MegaPixel Display |
| 3.3 NeXTdimension | `boot/nextstep33-hd.img` | the **board's** screen |
| 4.2 MegaPixel | `boot/openstep42-hd.img` | the MegaPixel Display |
| 4.2 NeXTdimension | `boot/openstep42-hd.img` | the **board's** screen |

The two NeXTdimension cases are the ones that exercise this package hardest: the
board's i860 has to get through its boot ROM in CS8 mode, clear CS8 and jump to
64-bit memory, run the kernel the host downloads to it, turn paging on, and draw
the Workspace — and the text that proves it is read back out of the board's own
framebuffer, not the host's.

## What counts as a pass

The check is `checkDiskBoot` in
`MacXT/Tests/MacXTTests/ZZDiskBootTests.swift`, which the matrix in
`MacXT/Tests/MacXTTests/i860XpBootMatrixTests.swift` calls once per case. It runs
the machine a device-second at a time and requires all of:

* the machine never throws and never stops — a second in which the instruction
  count does not move is a failure;
* the clock chip counts exactly the seconds the devices do;
* the words **File Viewer** appear in the text read from the display within the
  seconds allowed (200 on the MegaPixel Display, 300 with the board, which has
  its own ROM to get through first).

The text comes from `guestScreenText` (`InstallerBootTests.swift`) or, for the
board, `boardScreenText` (`DimensionTests.swift`). Set `i860Xp_MATRIX_OUT` to keep
a picture of each sample.

Each case boots a **copy** of the disk and deletes it afterwards, so the images
in `boot/` are never written to.

## Result on this package

It has been run after every change since, twenty-odd times, and has never been
allowed to fail. The first run, against `working-core` at `3cdaab5`:

```
i860Xp MATRIX 3.3 MegaPixel        first File Viewer at 40 device seconds   PASSED
i860Xp MATRIX 3.3 NeXTdimension    first File Viewer at 40 device seconds   PASSED
i860Xp MATRIX 4.2 MegaPixel        first File Viewer at 60 device seconds   PASSED
i860Xp MATRIX 4.2 NeXTdimension    first File Viewer at 60 device seconds   PASSED
✔ Test run with 1 test in 0 suites passed after 168.941 seconds.
```

169 host seconds for all four, so this is cheap enough to run after every file.

## Why this and not a screenshot

A screenshot has to be looked at. The screen text is a string: a test can assert
on it, and the same assertion holds whether the Workspace is drawn by the
MegaPixel Display or by the NeXTdimension board. The board case additionally
proves the i860 executed — the text is only there because the board's kernel
drew it.

## Knobs

| variable | default |
|---|---|
| `i860Xp_MATRIX_33` / `i860Xp_MATRIX_42` | `boot/nextstep33-hd.img`, `boot/openstep42-hd.img` |
| `i860Xp_MATRIX_ROM` | `~/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN` |
| `i860Xp_MATRIX_EEPROM` | `~/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin` |
| `i860Xp_MATRIX_SECONDS` | 200 without the board, 300 with it |
| `i860Xp_MATRIX_OUT` | not set; a folder keeps the pictures |

MacXT must be pointing at this working copy for the check to mean anything —
`.package(path: "../i860Xp")` in its `Package.swift`, not the published release.
