# Licensing notes for CPM_Workstation

CPM_Workstation as a whole is MIT-licensed (see `../LICENSE`), with one
deliberate exception described below.

## cc80 and GCC

`tools/cc80.py` (the C compiler) is an original, from-scratch
implementation written for this project. GCC was used as a *semantic
reference and donor*: the C expression grammar, operator precedence and
usual arithmetic conversions that cc80 implements follow the C
semantics that GCC documents and implements, and GCC source was read
while designing cc80's parser. No GCC source code is included in or
derived into cc80 v0.

If any future contribution takes GCC source code **verbatim** (or a
derivative of it), that portion of cc80 inherits GCC's licence:
**GPL-3.0-or-later** (the licence GCC files carry per their headers and
the GCC `COPYING3` file). The full text is preserved here as
`GPL-3.0.txt` (from the GCC repository, gcc-mirror/gcc, COPYING3).

In that event the affected files must be marked as GPL-3.0-or-later
in their headers, and the combined work must be distributed in a way
that satisfies both licences; the practical route is to keep any
GPL-covered code in separately identified files (GPL applies to those
files; MIT continues to apply to the rest of the project).

## NANO80 and GNU nano

`tools/nanocpm.asm` (the CP/M-resident editor) is likewise an original,
from-scratch implementation. GNU nano (GPL-3.0-or-later, C/ncurses)
was used as a *semantic reference* only: its key bindings, screen
layout, cut-buffer semantics and prompts define the behaviour NANO80
imitates. No nano source code is included in or derived into this
project (nor could it run on an 8080 under CP/M 2.2).

## VI80 and vi

`tools/vicp.asm` (the CP/M-resident modal editor) is an original,
from-scratch implementation. The original vi (BSD-licensed, PDP-11 C)
was used as a *semantic reference* only: its modal command/insert
concept, motion commands, operators and ex-style colon prompts define
the behaviour VI80 imitates. No vi source code is included in or
derived into this project (nor could PDP-11 C run on an 8080 under
CP/M 2.2). The same holds for the BSD vi line's descendants should
any of their behaviour ever be adopted; should verbatim code from a
BSD-licensed editor ever be taken, its 3-clause BSD licence terms
apply to those files and must be preserved with them.

## ADVENT80 and ADVENTURE

`tools/adventcp.asm` (the CP/M-resident adventure game) is likewise an
original, from-scratch implementation. Will Crowther and Don Woods'
original ADVENTURE (1976/1977) and its BSD-lineage descendants were
used as a *semantic reference* only: the cave setting, the two-word
parser style, the puzzle chain (keys/grate, lamp/darkness, caged bird
vs snake, treasures deposited for points) and the PLUGH/XYZZY
teleports define the behaviour ADVENT80 imitates, as a compact subset.
No ADVENTURE source code is included in or derived into this project
(the original is PDP-10 FORTRAN and could not run on an 8080 under
CP/M 2.2 anyway). Should any behaviour or text ever be taken verbatim
from a specific ADVENTURE version or descendant, that version's
licence terms apply to the affected material and must be preserved
with it.

## TET80 and BSD tetris

`tools/tetcp.asm` (the CP/M-resident Tetris game) is likewise an
original, from-scratch implementation. The BSD games collection's
tetris (BSD-licensed, C/ncurses) was used as a *semantic reference*
only: the 10x20 board, the seven shapes and their rotation
conventions, and the line-clear scoring idiom define the behaviour
TET80 imitates; TET80's turn-based gravity is an original deviation
forced by CP/M 2.2's lack of keypress timing. No tetris source code
is included in or derived into this project (nor could C/ncurses run
on an 8080 under CP/M 2.2). Should verbatim code from a BSD-licensed
game ever be taken, its licence terms apply to those files and must
be preserved with them.

## ROG80 and Rogue

`tools/rogcp.asm` (the CP/M-resident Rogue clone) is likewise an
original, from-scratch implementation. The original Rogue (AI Design
1980s releases, incl. the Rogue 5.x line; C/UNIX, BSD-lineage
licences) was used as a *semantic reference* only: the room-and-
corridor dungeon idiom, the 3x3 slot layout, the h j k l y u b n
movement set and the gold-pickup convention define the behaviour
ROG80 imitates, at the phase-0/1 subset. No Rogue source code is
included in or derived into this project (nor could 1980s C/UNIX
code run on an 8080 under CP/M 2.2). ROG80's level generator, PRNG
and all code are original. Should any behaviour or text ever be
taken verbatim from a specific Rogue version or descendant, that
version's licence terms apply to the affected material and must be
preserved with it.

## Everything else

The emulator (`cpmw/`), assembler (`tools/asm80.py`), filesystem
(`tools/cpmfs.py`), builder, the DRI-derived CCP and BDOS, our BIOS,
and all documentation and tests are covered by the project MIT licence.