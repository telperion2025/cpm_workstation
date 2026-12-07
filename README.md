# CPM_Workstation

A virtual CP/M 2.2 workstation for creating CP/M 2.2 software: a from-scratch
8080 emulator in Python with 128K banked RAM, a 5 MB hard disk, and an 80x25
terminal, running the real Digital Research CP/M 2.2 CCP+BDOS (assembled from
the Lineo-licensed DRI source) on a custom BIOS.

Part of the Pre-1990 Emulation Campaign (telperion2025/Pre1990_computer_history).

## Status
Complete through M6 + cc80 v0 + SYNTON 80 + CC80.COM (2026-12-07): boots the
real DRI CP/M 2.2 to `A>` with no BDOS errors; DIR/TYPE/ERA/SAVE work on A:,
B: and the 5MB C:; programs cross-assembled with our own asm80 run under CCP;
all four banked-RAM BIOS calls (BNKCAL/BNKCPY/BNKCPYR/BNKGET) work via the
trampoline; 59/59 tests green plus the CC80.COM battery (10/10,
`python3 tests/cc80cpm_bare.py`). CC80.COM, the CP/M-resident C compiler, is
rebuilt and green on all 10 test programs. BAS80.COM, a GW-BASIC-flavoured
BASIC interpreter resident on CP/M (16-bit signed integer arithmetic, string
vars, 1-D integer arrays, FOR/NEXT, GOSUB/RETURN, SAVE/LOAD), is green on all
29 battery cases (`python3 tests/basic_bare.py`, also in run_all as
test_basic). PAS80.COM, an FPC-flavoured Pascal compiler resident on CP/M
(signed 16-bit integers, 1-D arrays, for/while/repeat, procedures and
functions with `Result`, direct .COM emission), is green on all 22 battery
cases (`python3 tests/pascalcpm_bare.py`, also in run_all as test_pascal).
NANO80.COM, a Nano-flavoured full-screen editor resident on CP/M
(clean-room 8080 implementation, Tier-2 console escapes, 16 KB text
buffer, cut/paste, search, save/load), is green on all 20 battery cases
(`python3 tests/nanocpm_bare.py`, also in run_all as test_nano).
ADVENT80.COM, a Colossal Cave adventure game resident on CP/M
(clean-room 8080, 14-room cave subset, two-word longest-prefix parser,
five treasures, 60-point win, PLUGH/XYZZY), is green on all 60 battery
cases (`python3 tests/advent_bare.py`, also in run_all as test_advent).
TET80.COM, a Tetris game resident on CP/M (clean-room 8080, 10x20
board, seven shapes, turn-based gravity, deterministic piece order),
is green on all 34 battery cases (`python3 tests/tet_bare.py`, also
in run_all as test_tet).
ROG80.COM, a Rogue clone resident on CP/M (clean-room 8080, Rogue 5.x
fidelity, deterministic LCG level generation, 78x21 dungeons, gold,
26-monster ladder with depth-scaled spawns, awake chase AI, melee
combat, experience and levels, steal/drain/randwalk specials, death
screen, weapons/armour/potions/scrolls/wands/rings/food with pack,
inventory, wield/wear/quaff/read/zap/put-on/eat and pickup, hunger
with fainting and famine damage, stairs descent with depth scaling
and a persisting pack/wielded/worn across levels, hidden traps
(darts and trap doors, discovered traps show '^'), hp regeneration,
hunger warnings and an E:exp status readout, the amulet of Yendor
at depth 26 with '<' ascent and a win condition, interactive item
selection by pack letter with ESC cancel, a 'd' drop command, and
a score line at death/win, turn-based play),
is green on all
51 battery cases
(`python3 tests/rogue_bare.py`, also in run_all as test_rog).
Milestone M7 (STAT, PIP, polish) open.

## Writing software for the workstation

Ten routes: assembly with our own cross-assembler, C with cc80, C on the
machine itself with CC80.COM, BASIC on the machine itself with BAS80.COM,
Pascal on the machine itself with PAS80.COM, Forth with SYNTON 80, edit
text on the machine itself with NANO80 or VI80, or play Adventure on the
machine itself with ADVENT80, Tetris on the machine itself with TET80,
or Rogue on the machine itself with ROG80:

```sh
# Forth (SYNTON M3 port, see docs/04-synton80-spec.md)
python3 tools/asm80.py -o FORTH.COM --origin 0100h forth/synton80.asm
python3 tools/cpmfs.py disks/a.img put FORTH.COM FORTH.COM

# C (subset, see docs/03-cc80-spec.md)
python3 tools/cc80.py -o hello.asm hello.c
python3 tools/asm80.py -o hello.com --origin 0100h hello.asm
python3 tools/cpmfs.py disks/a.img put HELLO.COM hello.com

# or assembly directly
python3 tools/asm80.py -o hello.com --origin 0100h hello.asm

# BASIC on the machine itself (BAS80)
python3 tools/asm80.py -o BAS80.COM --origin 0100h tools/basiccpm.asm
python3 tools/cpmfs.py disks/a.img put BAS80.COM BAS80.COM

# Pascal on the machine itself (PAS80)
python3 tools/asm80.py -o PAS80.COM --origin 0100h tools/pascalcpm.asm
python3 tools/cpmfs.py disks/a.img put PAS80.COM PAS80.COM

# Editing on the machine itself (NANO80)
python3 tools/asm80.py -o NANO80.COM --origin 0100h tools/nanocpm.asm
python3 tools/cpmfs.py disks/a.img put NANO80.COM NANO80.COM

# Or vi on the machine itself (VI80)
python3 tools/asm80.py -o VI80.COM --origin 0100h tools/vicp.asm
python3 tools/cpmfs.py disks/a.img put VI80.COM VI80.COM

# Or Adventure on the machine itself (ADVENT80)
python3 tools/asm80.py -o ADVENT80.COM --origin 0100h tools/adventcp.asm
python3 tools/cpmfs.py disks/a.img put ADVENT80.COM ADVENT80.COM

# Or Tetris on the machine itself (TET80)
python3 tools/asm80.py -o TET80.COM --origin 0100h tools/tetcp.asm
python3 tools/cpmfs.py disks/a.img put TET80.COM TET80.COM

# Or Rogue on the machine itself (ROG80)
python3 tools/asm80.py -o ROG80.COM --origin 0100h tools/rogcp.asm
python3 tools/cpmfs.py disks/a.img put ROG80.COM ROG80.COM
```

cc80 (`tools/cc80.py`) compiles a C subset (int/char/void, pointers, 1-D
arrays, if/else, while/do/for, functions, unsigned compares) via the
pipeline C -> cc80 -> asm80 -> .COM, runnable under the real CCP.
`python3 tools/cc80.py --demo` prints a sieve-of-Eratosthenes demo.
GCC is used as semantic reference only; see LICENSES/README.md for the
licensing split. Milestones: docs/03-cc80-spec.md ("[TBD] v1/v2").

CC80.COM (`tools/cc80cpm.asm` + runtime `tools/cc80rt.asm`) is the same C
subset compiled *by the workstation itself*: a CP/M-resident compiler that
reads a .C source file, compiles it in one pass to a TPA-memory image, links
against a built-in runtime blob (putchar/puts/getchar/exit/printnum, 16-bit
mul/div/mod/shift, unsigned compares) and writes a ready-to-run .COM, all
under CCP. Build it on the host with the blob generator, put it on a disk,
then at the `A>` prompt:

```
A> CC80 DEMO.C          (writes DEMO.COM; runs like any other program)
```

Design, ABI, blob layout and deviations: docs/05-cc80-cpm-spec.md.
Battery: `python3 tests/cc80cpm_bare.py` (bare-8080 harness, 10 programs).

SYNTON 80 (`forth/synton80.asm`) is a 3.6 KB Forth interpreter ported from
the SYNTON M3 kernel of the synthetic Jupiter Ace project: 66 words,
indirect-threaded, compiler (colon definitions, IF/ELSE/THEN, BEGIN/UNTIL,
DO/LOOP, ." VARIABLE CONSTANT CREATE), BASE-aware number input. At the
CCP prompt run FORTH, define words interactively, and leave with BYE
(warm boot back to `A>`). Design, deviations and milestones:
docs/04-synton80-spec.md.

PAS80.COM (`tools/pascalcpm.asm` + runtime `tools/pascalrt.asm`, blob
stamped by `tools/pascalgen.py`) is a Free-Pascal-flavoured Pascal
compiler resident on CP/M: it reads a `.PAS` source file, compiles it in
one pass straight to machine code (no assembler step), links against a
built-in runtime blob and writes a ready-to-run `.COM`, all under CCP.
Integer-only (16-bit signed), with `Result`-style function returns.
At the `A>` prompt:

```
A> PAS80 SIEVE.PAS     (writes SIEVE.COM; runs like any other program)
```

Design, ABI and FPC deviations: docs/06-pas80-cpm-spec.md.

NANO80.COM (`tools/nanocpm.asm`) is a Nano-flavoured full-screen editor
resident on CP/M 2.2: title bar with file name/line/col, a 21-line text
window, two shortcut rows and a nano-style status line. Full cursor
movement (ANSI arrows via BDOS 6 with Tier-2 console escapes, ^F/^B/^N/^P,
^A/^E, ^Y/^V pages), typing with BS/DEL/TAB, ^D, ^K cut line with
consecutive-append, ^U paste, ^W case-insensitive forward search with
wrap, ^O write out (CRLF, ^Z-padded, FCB-parsed name, default .TXT),
^X exit with a modified-buffer prompt, ^G help, ^C position. Nano itself
is GPL-3.0+ C/ncurses, so NANO80 is a clean-room 8080 implementation with
Nano as semantic reference only (see LICENSES/README.md); design and
deviations: docs/07-nano80-cpm-spec.md.
Battery: `python3 tests/nanocpm_bare.py` (bare-8080 harness; decodes the
editor's escape output through the real console and asserts on the
rendered 80x25 screen).

VI80.COM (`tools/vicp.asm`) is a vi-flavoured modal editor resident on
CP/M 2.2: rows 1-23 are a text window with vi's `~` markers past the
buffer end, row 24 is the `:`/`/` prompt and message line, row 25 the
status line (name, [Modified], line/col, COMMAND/INSERT). Command mode:
h j k l and the ANSI arrows, 0/$/^, w/W/b/B/e/E word motions, G, ^F/^B
pages, ^D/^U half-pages, x/X, dd/dw/d$ via a pending-operator, D/C/S/s,
r, J, u (single-level undo), p/P, /search with n/N, i/I/a/A/o/O into
insert mode, ESC back (a lone ESC eats one char to test for a CSI
sequence), :w/:q/:q!/:wq/:x, ZZ, ^G position. Save format is the CP/M
convention (CRLF, ^Z-padded). Original vi is under the BSD licence but
is PDP-11 C; VI80 is a clean-room 8080 implementation with vi as
semantic reference only (see LICENSES/README.md); design and
deviations: docs/08-vi80-cpm-spec.md.
ADVENT80.COM (`tools/adventcp.asm`) is a Colossal Cave adventure game
resident on CP/M 2.2: a compact cave of 14 rooms with a two-word
longest-prefix parser (verb/noun dictionaries, THE/A/AN skipped), the
classic surface puzzle chain (keys unlock the steel grate, the lit
lamp is needed underground, two blind moves in the dark end in a pit,
a caged songbird scares off the snake at the fork) and five treasures
worth 12 points each when deposited at the well house, 60 points wins.
PLUGH and XYZZY teleport road<->well house and road<->slit as in the
original. The original ADVENTURE (Crowther 1976/Woods 1977) is PDP-10
FORTRAN, so ADVENT80 is a clean-room 8080 implementation with the
original as semantic reference only (see LICENSES/README.md); design
and deviations: docs/09-advent80-cpm-spec.md.
Battery: `python3 tests/advent_bare.py` (60 cases, bare-8080 harness,
incl. a full walkthrough to the 60-point win; also in run_all as
test_advent).

At the `A>` prompt run ADVENT80; move with NORTH/SOUTH/EAST/WEST/UP/
DOWN/IN/OUT or GO <direction>, and quit back to `A>` with QUIT.

TET80.COM (`tools/tetcp.asm`) is a Tetris game resident on CP/M 2.2:
a 10x20 board with side panel (NEXT, SCORE, LINES, PIECES), the seven
shapes with four rotations each, line clears scoring 10/30/50/80,
and a 16-bit score. CP/M 2.2 cannot time keypresses, so gravity is
**turn-based** (documented deviation, like VI80's escape compromise):
the piece falls one row after every successful command, `.` or J is a
gravity-only step, SPACE is a hard drop, and the piece locks when
gravity is blocked. Piece order comes from a deterministic LCG
(`seed 66h`: T,Z,I,I,T,T,J,L,...). Keys: H/L slide, K rotate, J/`.`
step, SPACE drop, Q quit; ANSI arrows also work. BSD tetris is
C/ncurses, so TET80 is a clean-room 8080 implementation with it as
semantic reference only (see LICENSES/README.md); design and
deviations: docs/10-tet80-cpm-spec.md.
Battery: `python3 tests/tet_bare.py` (34 cases, bare-8080 harness
with a byte-exact Python twin, a planner that scripts a line clear,
and a game-over soak; also in run_all as test_tet).

ROG80.COM (`tools/rogcp.asm`) is a Rogue clone resident on CP/M 2.2
(phases 0-4 + 3b + 5 + 6 + 7 of a Rogue 5.x-fidelity port): a 78x21 dungeon of up to
nine rooms in a 3x3 slot grid with deterministic level generation
(the core-spec PRNG, seed from the command tail: `A> ROG80 1234`,
default 1), L-shaped corridors with doors, stairs, gold piles, and
8-way movement (h j k l y u b n, ANSI arrows; `.` / SPACE / s rest,
Q quits; 'i' inventory, 'w' wield, 'W' wear, 'q' quaff, 'r' read
scroll, 'z' zap wand, 'p' put on ring, 'e' eat food, 'd' drop;
each of w/W/q/r/z/p/e/d then prompts for a pack letter a..h
(ESC cancels with "never mind", invalid keys are ignored); '>' on the
stairs descends a level, '<' ascends). Walking onto gold or an item
picks it up:
weapons ')', armour '[', potions '!', scrolls '?', wands '/',
rings '=' and food '%' lie on the floor; descending
keeps hp, stats, gold, pack, weapon and armour. Hunger ticks every
turn (eat to restore; warnings at hungry/weak, then fainting,
famine damage and death). The player regenerates 1 hp every fourth
turn up to maximum. Hidden traps spawn per level: stepping on a
dart trap costs 1+RAND(6) hp, a trap door drops the player a level
(discovered traps render '^'). At depth 26 the stairs are replaced
by the amulet of Yendor (glyph '"'); '<' on the stairs ascends a
level, and ascending from depth 1 carrying the amulet WINS ("you
escaped with the amulet of yendor", then a key warm-boots). Death
and win frames end with a score line, " score: N" (N = carried
gold, per the core-spec). Status line:
F:depth H:hp/max S:str G:gold L:level E:exp. The original Rogue (AI
Design, 1980s C/UNIX) is the semantic reference only, per the
project's clean-room doctrine (see LICENSES/README.md); design and
deviations: docs/11-rog80-cpm-spec.md.
Battery: `python3 tests/rogue_bare.py` (51 cases, bare-8080 harness
with a byte-exact Python twin of the PRNG, map generator, movement,
gold, monsters, items, scrolls/wands/rings, hunger, traps,
regeneration, descent, the amulet level and the win condition, the
letter-selection and drop flows and the score line;
also in run_all as test_rog).

Battery: `python3 tests/pascalcpm_bare.py` (bare-8080 harness, 22
programs, incl. a sieve of Eratosthenes).

## Quick start
```sh
python3 tools/build.py          # assemble CCP+BDOS+BIOS -> assets/cpm_sys.bin
python3 tests/run_all.py        # full test gate (builds images at test time)
python3 ui/tk_frontend.py       # 80x25 tkinter front-end (auto-formats ./disks)
python3 tools/cpmfs.py disks/a.img put HELLO.COM hello.com   # host -> CP/M
```
Binaries (system image, disk images, .COM files) are not committed; build
them locally with the commands above.

## Layout
- cpmw/ — emulator package (8080 core, memory, console, disks, machine)
- ui/tk_frontend.py — tkinter front-end (80x25)
- tools/asm80.py — own 8080 cross-assembler (AS-syntax subset)
- tools/cc80.py — own C-subset cross-compiler (C -> asm80 -> .COM)
- tools/cc80cpm.asm — CC80.COM: CP/M-resident C compiler (assembles via asm80)
- tools/cc80rt.asm — CC80 runtime library source (blob, stamped by cc80gen)
- tools/cc80gen.py — stamps the runtime blob into cc80cpm.asm and builds CC80.COM
- tools/pascalcpm.asm — PAS80.COM: CP/M-resident Pascal compiler (via asm80)
- tools/pascalrt.asm — PAS80 runtime blob source (stamped by pascalgen)
- tools/pascalgen.py — stamps the runtime blob into pascalcpm.asm
- tools/nanocpm.asm — NANO80.COM: CP/M-resident full-screen editor (via asm80)
- tools/vicp.asm — VI80.COM: CP/M-resident vi-flavoured modal editor (via asm80)
- tools/adventcp.asm — ADVENT80.COM: CP/M-resident Colossal Cave game (via asm80)
- tools/tetcp.asm — TET80.COM: CP/M-resident Tetris game (via asm80)
- tools/rogcp.asm — ROG80.COM: CP/M-resident Rogue clone (via asm80)
- tools/build.py — assemble CCP/BDOS/BIOS into the system image
- tools/cpmfs.py — host-side CP/M filesystem (put/get/dir on images)
- forth/synton80.asm — SYNTON 80 Forth interpreter source
- tests/ — suites; python3 tests/run_all.py (incl. tests/cc80/*.c, forth_*)
- docs/ — specs (02-spec.md, 03-cc80-spec.md, 04-synton80-spec.md,
  05-cc80-cpm-spec.md, 06-pas80-cpm-spec.md, 07-nano80-cpm-spec.md,
  08-vi80-cpm-spec.md, 09-advent80-cpm-spec.md, 10-tet80-cpm-spec.md,
  11-rog80-cpm-spec.md)
- assets/ — DRI sources (Lineo licence), our BIOS, built system image

## Licence
Own code: MIT (LICENSE). cc80 uses GCC as semantic reference only;
anything ever taken verbatim from GCC would be GPL-3.0-or-later
(LICENSES/); NANO80 uses nano and VI80 uses vi as semantic reference
only (LICENSES/README.md). SYNTON 80 is a clean-room port of Andrew's own SYNTON M3
kernel (telperion2025/jupiter_ace, MIT). CP/M 2.2 source/binaries:
special license by Lineo, Inc. (see assets/LICENSE.cpm22.txt), mirrored
from brouhaha/cpm22.