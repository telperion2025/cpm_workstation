# 10 — TET80: the CP/M-resident Tetris game

TET80.COM is a **Tetris game** resident on CP/M 2.2, written from
scratch in 8080 assembly (`tools/tetcp.asm`), following the
architecture conventions of the project's other resident tools
(NANO80, VI80, ADVENT80): direct BDOS console I/O (functions 2, 9
and 6), no file access while playing, ANSI/Tier-2 console escapes
for the full-screen board, warm boot to `A>` on QUIT or game over.

## Licensing: BSD tetris as semantic reference only

The BSD games collection's tetris (BSD-licensed, C/ncurses) cannot
run on an 8080 under CP/M 2.2, and no tetris source is included in
or derived into this project. TET80 is therefore a **clean-room
implementation**: the 10x20 board, the seven shapes and their
rotation conventions, and the line-clear scoring idiom follow the
original's documented behaviour as *semantic reference*, exactly as
GCC is reference for cc80, nano for NANO80, vi for VI80 and
ADVENTURE for ADVENT80 (see `LICENSES/README.md`).

## Build and usage

```sh
python3 tools/asm80.py -o TET80.COM --origin 0100h tools/tetcp.asm
python3 tools/cpmfs.py disks/a.img put TET80.COM TET80.COM
```

```
A> TET80
```

The game needs no arguments and keeps all state in RAM. The screen
is the board (10 columns x 20 rows, drawn between `|` borders) with
a side panel: NEXT (the next piece), SCORE, LINES, PIECES, and the
key help.

## Command set

- **H** or left-arrow — slide left
- **L** or right-arrow — slide right
- **K** or up-arrow — rotate clockwise
- **J**, `.` or down-arrow — gravity-only step (no other effect)
- **SPACE** — hard drop (fall to the floor, lock)
- **Q** — quit back to `A>`

Lowercase is accepted. ANSI arrow sequences (ESC [ A/B/C/D) are
decoded with the same lone-ESC pushback idiom as VI80. Blocked moves
and rotations consume nothing (the piece stays put, no gravity).

## Deviations from tetris (documented)

1. **Turn-based gravity.** CP/M 2.2 console input cannot time
   keypresses, so there is no clock-driven fall. Instead the piece
   falls one row after **every successful command** (a move,
   rotation or gravity step that changes state); a blocked command
   changes nothing. The piece locks when a gravity step is blocked,
   exactly as if it had landed. This mirrors VI80's documented
   escape-sequence compromise: the game adapts the idiom of the
   host rather than the host to the game.
2. **Deterministic piece order.** Pieces come from an 8-bit LCG,
   `RN = (RN * 75 + 74) mod 256`, piece = `RN mod 7 + 1`, seed
   `66h`. The opening order is T, Z, I, I, T, T, J, L, ... — fixed,
   not random, which keeps play reproducible and the battery
   exact.
3. **Scoring.** +1 per piece locked; line clears score 10/30/50/80
   for 1/2/3/4 lines. Score is 16-bit. Game over is a spawn
   collision; the final frame prints GAME OVER with score, lines
   and pieces, then warm-boots.

## Memory and I/O layout

Image origin 0100h; `jmp START` then the RAM cells: BOARD (200
bytes, row-major, 10 per row), CURS/CURR/CURX/CURY (current piece),
NEXTS, RN, SCOREL/SCOREH (16-bit), LINES, PIECES, GAMEF, the
collision scratch (PBK, TMPX/TMPY/TMPR, CDX/CDY, BKBAK), LINECLR
scratch, the digit-conversion scratch and the 74-byte line buffer
LB used for rendering. Tables: PTAB (7 shapes x 4 rotations x 4
cells, flat `dx,dy` byte pairs), CHTAB (shape letters) and SCTAB
(clear scores). Console output is BDOS 2/9 with ESC sequences
(Erase[2J clear, position, and per-row prints); input is BDOS 6
with E=0FFh polls.

## Tests

`python3 tests/tet_bare.py` (also in run_all as test_tet): a
bare-8080 battery of 34 cases that runs the real image on the
project's 8080 core with a BDOS stub. It includes a byte-exact
Python "twin" of the game's semantics (same PTAB, LCG and
turn-based rules) compared frame-by-frame against the rendered
output, a planner that scripts a line clear through the real
game, a game-over soak (~11 hard drops), arrow/ESC pushback tests
and warm-boot checks.