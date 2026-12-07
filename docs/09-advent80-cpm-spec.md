# 09 — ADVENT80: the CP/M-resident Colossal Cave game

ADVENT80.COM is a **Colossal Cave adventure game** resident on CP/M 2.2,
written from scratch in 8080 assembly (`tools/adventcp.asm`), following
the architecture conventions of the project's other resident tools
(NANO80, VI80): direct BDOS console I/O, no file access while playing,
warm boot to `A>` on QUIT. It implements a compact subset of the classic
Crowther/Woods cave with the same puzzle structure and scoring idiom.

## Licensing: ADVENTURE as semantic reference only

The original ADVENTURE (Will Crowther 1976, Don Woods 1977) is PDP-10
FORTRAN. FORTRAN-on-a-PDP-10 cannot run on an 8080 under CP/M, and no
ADVENTURE source or database is included in or derived into this
project. ADVENT80 is therefore a **clean-room implementation**: the
cave setting, the two-word parser style, the puzzle chain (keys and
the grate, the lamp and the darkness, the caged songbird and the
snake, treasures deposited for points) and the PLUGH/XYZZY teleports
follow the original's documented behaviour as *semantic reference*,
exactly as GCC is reference for cc80, nano for NANO80 and vi for VI80
(see `LICENSES/README.md`).

## Build and usage

```sh
python3 tools/asm80.py -o ADVENT80.COM --origin 0100h tools/adventcp.asm
python3 tools/cpmfs.py disks/a.img put ADVENT80.COM ADVENT80.COM
```

```
A> ADVENT80
```

The game needs no arguments; it runs entirely in the TPA and keeps all
state in RAM (there is no save-file facility; QUIT ends the game).

## Command set

Input is a line of one or two words, upper-cased by the game; `THE`,
`A` and `AN` are skipped. Verbs match by **longest prefix**, so `N`,
`NO`, `NOR` all mean NORTH.

- **Movement**: NORTH/SOUTH/EAST/WEST/UP/DOWN/IN/OUT, or `GO
  <direction>`. Unambiguous single letters work (`N`, `S`, `E`, `W`,
  `U`, `D`, `I`, `O`).
- **Looking**: LOOK (re-describe room), INVENTORY.
- **Objects**: TAKE/GET, DROP, CATCH (the songbird; requires the
  cage), OPEN (the grate; requires the keys), LIGHT/EXTINGUISH (and
  OFF for the lamp), DRINK (water), EAT (the food), FILL (the bottle
  at a stream).
- **Teleports**: PLUGH (road <-> well house), XYZZY (road <-> slit),
  as in the original.
- **Meta**: SCORE, HELP, QUIT.

## The cave subset (compact)

14 rooms: the road, the well house, two forest stretches, the valley,
the slit, the steel grate (locked), the passage below, the hall of
mists, the fork (snake!), and four treasure rooms (jewel, silver,
gallery, and the coins' chamber). Cave rooms are dark: moving in the
dark is answered with a warning; a **second** blind move is fatal
(the classic pit). Five treasures (gold, diamonds, silver bar,
jewelry, coins) are worth 12 points each when DROPped inside the well
house; **60 points wins**. The snake at the fork blocks progress
south until the songbird (catchable only while carrying the cage) is
held.

## Deviations from the original (required by context)

- **Scale**: 14 rooms, 11 objects, 5 treasures, 60 points — the
  original's 140-room, 350-point database does not fit a CP/M TPA
  conveniently and is not reproduced.
- **Parser**: fixed two-word longest-prefix verb+noun dictionaries
  instead of the original's FORTRAN vocabulary tables; unknown words
  get "I don't know how to do that." / "I see no <noun> here."
- **Death**: the pit death is a plain jump to the cold-start path
  (`jmp 0` style restart of the game state), not the original's
  resurrection offer.
- **No save/restore**: CP/M 2.2 FCB round-tripping of game state is
  left out; a session is a session.
- **No dwarves/pirate/wizard**: the compact subset keeps the
  deterministic puzzle chain only.

## Memory layout

Code at `0100h` (origin), assembled image about 6.9 KB. RAM cells
immediately after the entry jump at `0100h`:

```
CURRM   current room          LAMPF   lamp lit flag
GRATU   grate unlocked        GRATO   grate open
WATERF  bottle has water      BIRDC   bird caught
SNAKEF  snake gone            DARKN   darkness warning issued
VERBC/NOUNC  parsed words     GWPOS/GWLEN/GWCOD  get-word scratch
W1/W2   word buffers (10 each)
OBJRM   per-object room table (0 = carried/in-limbo)
```

Data tables in the image: `ROOMT` (11 bytes/room: description pointer,
flags, 8 exit slots), `OBJT` (4 bytes/object: name pointer, room,
flags), `VERBD`/`NOUND` (dictionary entries `"WORD",0,code`,
0-terminated). Console I/O is BDOS function 10 (buffered line) for
input and BDOS 9 for text.

## Tests

`tests/advent_bare.py` — 60 cases on the bare-8080 harness, covering
the parser, every room's exits and descriptions, the full puzzle
chain and a **complete walkthrough to the 60-point win**, plus the
dark-death, snake-block and unknown-word paths. Also runs in
`tests/run_all.py` as `test_advent`.