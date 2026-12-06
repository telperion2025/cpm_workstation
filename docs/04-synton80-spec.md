# SYNTON 80 — a Forth interpreter for CP/M 2.2

SYNTON 80 is a port of the SYNTON M3 Forth kernel from the synthetic
Jupiter Ace ROM project (telperion2025/jupiter_ace) to the 8080/CP/M 2.2
workstation. Same indirect-threaded design, same dictionary layout, same
word set and calling convention as the Z80 original; the Ace's hardware
words (AT/PLOT/BEEP/INKEY/SAVE/LOAD/CLS) are dropped and console I/O goes
through the BDOS (`CALL 5`).

Everything lives in one 3.6 KB `.COM`:

```sh
python3 tools/asm80.py -o FORTH.COM --origin 0100h forth/synton80.asm
python3 tools/cpmfs.py disks/a.img put FORTH.COM FORTH.COM
# at the CCP prompt:  FORTH
```

Banner: `SYNTON 80 CP/M 2.2`. `BYE` jumps to 0000h (warm boot) and lands
back at the `A>` prompt with no BDOS errors.

## [S] Machine model — Z80 registers vs 8080 cells

The Z80 kernel keeps state in registers (IX = IP, SP = return stack,
IY = data stack); the 8080 has too few registers, so SYNTON 80 keeps the
same state in RAM cells at the base of the TPA image:

| Cell      | Role                                                     |
|-----------|----------------------------------------------------------|
| IP        | interpretation pointer (Z80: IX)                          |
| RSPC      | software return-stack pointer, grows DOWN from RSTOP      |
| SPARE     | data-stack pointer, grows UP (SYNTON model)               |
| STKBOT    | HERE: dictionary / compile pointer                       |
| LATESTC   | newest word's len-field address                           |
| FLAGSC    | bit 6 = compiling                                        |
| BASEC     | numeric base (16-bit cell, `BASE !` stores a cell)       |
| INPTR/ENDBUF | input scan window (TIB = the CP/M DMA buffer at 0080h) |
| CTRLSP    | control-stack pointer for IF/THEN backpatching (CTRLSTK) |
| PAD       | word buffer: len byte + 31 characters                    |
| CODEC, LENTC, PNSTART, T0C..T3C | create_header / number / print temps |
| TMPCELL   | EXEC_WORD thread: [cfa][STOP_CF]                         |

The hardware stack (SP = 0DE00h) is used only for subroutine calls and
transient saves. On entry to every word HL = its body address (cfa+2).

NEXT: `DE = mem16(IP); IP += 2; BC = mem16(cfa); HL = cfa+2; (BC)`.
A thread cell holds a code-field address; `mem16(cfa)` is DOCOLON for a
colon word or a primitive routine address. The compiler's hidden words
(LIT BRANCH ?BRANCH EXIT DO LOOP ." DOCOLON) are single `dw` cells
(H_LIT etc.) that act as synthetic cfas; that is why `."` reads its count
byte from IP, not HL.

## [S] Dictionary layout

```
[name, last char |80h][2 pad bytes][link, 2][len | 40h if immediate]
W_name: [code, 2 bytes][body...]
```

- `LATESTC` walks W_ (len-field) addresses; search returns cfa = W_+1.
- `create_header` (DE = code address) returns HL = body = W_+3.
- The assembled dictionary is the last data in the image, so DICTEND (the
  initial HERE) is the top of the image and compiled words grow into free
  TPA, never into this code.
- 66 words, oldest DUP .. newest BYE; search starts at BYE.

Word set: DUP DROP SWAP OVER ?DUP PICK + - * /MOD / MOD NEGATE ABS MIN
MAX SGN 1+ 1- 2+ 2- = < > 0= 0< U< NOT AND OR XOR @ ! C@ C! HERE , C,
ALLOT >R R> I J EMIT KEY CR SPACE SPACES . TYPE BASE : ; IF ELSE THEN
BEGIN UNTIL DO LOOP ( ." VARIABLE CONSTANT CREATE BYE.

Immediate words: : ; ( IF DO ." ELSE THEN LOOP BEGIN UNTIL VARIABLE
CONSTANT CREATE.

## [S] DO/LOOP frame

The software return stack (RSPC) carries the frame:
index at [RSPC], limit at [RSPC+2] (P_DO pushes the limit first, then the
index). `I` reads [RSPC], `J` reads [RSPC+4]. The DO thread cell carries
an offset used only by the zero-iterations skip; LOOP's branch offset is
backpatched to the first body cell by C_LOOP, and DO's offset to the cell
after LOOP. Interpretive DO ... LOOP (outside a colon definition) is not
supported: there is no compiled body to branch back to — SYNTON-faithful.

## [S] Input/output

- Line input: BDOS function 10 into the DMA buffer at 0080h; ENDBUF =
  0082h + length; word() scans INPTR..ENDBUF, blanks delimit.
- Numbers: input honours BASE (digits 0-9 A-Z, leading '-'); output is
  always signed decimal via the pdigit ladder 10000/1000/100/10/1 with
  leading-zero suppression (SYNTON M3 behaviour; `.` adds one trailing
  space).
- `."` skips exactly ONE leading space (SYNTON M3 prints it).
- bad word: print `?` + CRLF, clear the compiling flag, reset CTRLSP and
  the data stack (SPARE = STKBOT+12), return to the outer loop.
- `VARIABLE` pops an initial value from the stack (SYNTON M3 behaviour);
  `CREATE` leaves HERE at the body.

## [C] Provenance and licence

Clean-room port written for this project from the SYNTON M3 kernel in
telperion2025/jupiter_ace (Andrew's own MIT code, (c) 2026 Andrew
Christison). No third-party Forth source was consulted. Same licence as
the rest of the workstation's own code: MIT (see LICENSE).

## Status

Complete and green (2026-12-06):

- `tests/forth_bare.py` — 27-line session battery on a bare 8080 with a
  stub BDOS (arithmetic, : definitions, DO LOOP, IF ELSE THEN, BEGIN
  UNTIL, VARIABLE, CONSTANT, BASE, /MOD, error handling, BYE). All pass,
  exact output.
- `tests/forth_smoke.py` — real-machine test: FORTH.COM round-trips
  through cpmfs, boots from the CCP, banner, session, BYE warm-boots to
  `A>`. All pass.
- `tests/run_all.py` includes the `test_forth` suite; 59/59 green.

## [TBD] v1

ROLL FORGET FIND NUMBER <# #S SIGN #> QUIT +LOOP, base-aware number
output, interpretive DO/LOOP via a scratch definition, more stack
shuffling, hardware/console words as they become useful.