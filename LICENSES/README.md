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

## Everything else

The emulator (`cpmw/`), assembler (`tools/asm80.py`), filesystem
(`tools/cpmfs.py`), builder, the DRI-derived CCP and BDOS, our BIOS,
and all documentation and tests are covered by the project MIT licence.
