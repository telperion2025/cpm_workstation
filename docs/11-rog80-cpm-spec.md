# 11 — ROG80: the CP/M-resident Rogue clone

ROG80.COM is a **Rogue clone** resident on CP/M 2.2, written from
scratch in 8080 assembly (`tools/rogcp.asm`), following the
architecture conventions of the project's other resident tools
(NANO80, VI80, ADVENT80, TET80): direct BDOS console I/O (functions
2, 9 and 6), no file access while playing, ANSI/Tier-2 console
escapes for the full-screen playfield, warm boot to `A>` on QUIT.

This covers phases 0-4 + 3b + 5 + 6 + 7 of an Option A port (close Rogue 5.x
clone, full tables) per the ROGUE project's core-spec: deterministic
level generation, movement, gold, monsters, chase AI, melee combat,
experience/levels, the death screen, items (weapons, armour,
potions, scrolls, wands, rings, food, pack/inventory), hunger with
fainting/famine, stairs descent with depth scaling, the phase-5
polish (hidden traps, hp regeneration, hunger warnings, an E:exp
status readout), and the phase-6 amulet of Yendor with the win
condition are in.

## Licensing: Rogue as semantic reference only

The original Rogue (AI Design 1980s releases, C/UNIX) cannot run
on an 8080 under CP/M 2.2, and no Rogue source is included in or
derived into this project. ROG80 is therefore a **clean-room
implementation**: the room-and-corridor dungeon idiom, the
movement set and the gold convention follow the original's
documented behaviour as *semantic reference*, exactly as GCC is
reference for cc80 and ADVENTURE for ADVENT80 (see
`LICENSES/README.md`).

## Build and usage

```sh
python3 tools/asm80.py -o ROG80.COM --origin 0100h tools/rogcp.asm
python3 tools/cpmfs.py disks/a.img put ROG80.COM ROG80.COM
```

```
A> ROG80 1234
```

The optional decimal argument seeds the level generator (default
1). The screen is a 78x21 playfield (screen rows 2-22), a message
line at row 1 and a status line at row 24: `F:1 H:12/12 S:16 G:0
L:1 E:0` (floor/depth, hp, strength, gold, level, experience).

## Command set

- **h j k l** and **y u b n** — move west/east/north/south and the
  four diagonals (ANSI arrows map to h/j/k/l)
- **.** / SPACE / **s** — rest (consume a turn)
- **i** — inventory: show the pack, any key dismisses (no turn)
- **w** / **W** — wield a weapon / wear armour: the game prompts
  for a pack letter a..h; ESC cancels ("never mind", no turn);
  invalid, empty or wrong-kind keys are ignored (the prompt
  repeats); none of the kind -> "you have no weapon/armour", no
  turn; success is "you are wielding/wearing the ..." (a turn)
- **q** — quaff a potion (prompts for a pack letter; heal
  1+RAND(8), extra heal 1+RAND(16) and MAXHP+1, or strength
  STRC+1; a turn; none ->
  "you have no potion", no turn)
- **r** — read a scroll (prompts for a pack letter): teleport
  scatters the
  player to a random free room cell ("you feel a wrenching
  sensation"), sleep puts the monsters to sleep SLP=3+RAND(3)
  turns ("the monsters fall asleep"); a turn; none -> "you have
  no scroll", no turn)
- **z** — zap a wand (prompts for a pack letter) at the nearest living
  monster (manhattan, first slot wins ties): drain 1+RAND(8), fire
  2+RAND(16) damage ("your wand hits/destroyed the ..."; no target
  -> "your wand fizzles", turn still consumed); a wand starts with
  4+RAND(5) charges and an empty wand is removed from the pack;
  none -> "you have no wand", no turn)
- **p** — put on a ring (prompts for a pack letter), replacing
  (and losing)
  any worn ring: protection +1 AC, strength +2 player damage
  ("you are wearing the ..."); a turn; none -> "you have no ring",
  no turn)
- **e** — eat a food ration (prompts for a pack letter): HUNG+150
  clamped
  to 255 ("that tasted great"); a turn; none -> "you have no food",
  no turn)
- **d** — drop: prompts for a pack letter (any kind); the item
  lands on the floor under the player ("you dropped the ...",
  a turn, then the monster turn). An empty pack -> "you have
  nothing to drop" (no turn); if all six ITMT floor slots are
  taken -> "there is no room to drop that here" (no turn, the
  item stays packed). Dropping the wielded weapon, worn armour
  or worn ring unequips it; a dropped wand's charges are lost
  (the floor slot stores only the type, so a re-picked wand
  is fresh, as with item spawn loot).
- **>** — descend when standing on the stairs `>` (DEPTH+1, the
  level regenerates from the continuing PRNG stream, "welcome to
  level N"; prints "you see no stairs here" otherwise)
- **<** — ascend when standing on the stairs `>` (DEPTH-1, the
  level regenerates, "welcome to level N"; from depth 1 with the
  amulet of Yendor in the pack the game is WON: "you escaped with
  the amulet of yendor", one key, warm boot; without it "there is
  nothing up there", no turn; off the stairs "you see no stairs
  here")
- **Q** — quit back to `A>` ("Thanks for playing ROG80.")

Movement into void or wall is blocked and consumes nothing (no
turn). Walking onto a gold pile picks it up: "you found N gold";
walking onto a floor item picks it up into the first free pack slot
("you found a ...", or "your pack is full" and it stays).
Moving into a monster attacks it instead of moving (a turn).

## Monsters (phase 2)

Up to six monsters occupy a level. Spawn (after gold): n = 2+RAND(3)
monsters; each picks a type from the 26-entry monster table
(a..z: aquator..zombie, rows [dmin,dmax,hp,arm,hit,dmg,exp,special])
by counting depth-eligible entries and taking entry RAND(count);
the cell is a random interior room cell (room RAND(RNUM)),
redrawn while it lands on the player. All monsters are awake.

Each turn every living monster acts in slot order: if adjacent
(raw |dx|<=1 and |dy|<=1) it attacks: hit if 1+RAND(20)+hit >=
10+LVL+AC (AC = worn armour value, 0 bare), damage 1+RAND(dmg); special 1 (leprechaun, nymph) steals
all gold and vanishes without damage; special 2 (rattlesnake)
also drains STRC by 1 (minimum 1, "you feel weaker now"); HP at 0
sets the death flag ("you died", one more key, warm boot).
Otherwise it moves: greedy sign chase trying (dx,dy), (dx,0),
(0,dy) onto free cells (passable, unoccupied, not the player);
special 3 monsters (bat) wander with COIN: on coin 1 they chase,
on coin 0 they step in direction RAND(8) from an 8-entry table.

The player bumps to attack: hit if 1+RAND(20)+LVL+weapon hit
bonus >= the monster's armour, damage 1+RAND(STRC/2 + weapon dmg
bonus); a kill adds the
monster's exp, and EXPL >= LVL*10 levels up (LVL+1, MAXHP+2,
HP=MAXHP, "you feel stronger now"). Rest ('.' SPACE s) passes a
turn and lets every monster act.

## Items (phase 3)

Up to three items spawn per level (after monsters): n = 1+RAND(3);
each picks a type RAND(19) from the 19-entry item table (rows
[kind,stat,stat]): weapons (kind 1, [hit bonus, dmg bonus]): mace
0/1, long sword 1/3, two-handed sword 2/5; armour (kind 2, [ac,
0]): leather 2, ring mail 3, scale mail 4, chain mail 5, banded
mail 6, plate mail 7; potions (kind 3, [code, 0]): 1 heal,
2 extra heal, 3 strength; scrolls (kind 4, [code, 0]): 1 teleport,
2 sleep; wands (kind 5, [code, 0]): 1 drain (1+RAND(8)), 2 fire
(2+RAND(16)); rings (kind 6, [code, 0]): 1 protection (+1 AC),
2 strength (+2 damage); food (kind 7, [code, 0]): ration (HUNG+150,
clamped to 255). The item goes into the first free of six
floor slots at a random interior room cell (room RAND(RNUM),
redrawn while it lands on the player); glyphs: weapon ')' armour
'[' potion '!' scroll '?' wand '/' ring '=' food '%'. The pack is
eight slots, picked up in slot order; a looted wand starts with
4+RAND(5) charges (WAUX mirrors the pack slot for slot).

## Hunger, sleep and rings (phase 3b)

Every turn (MTURN head) the hunger counter HUNG ticks: above 0 it
decrements; at 0 the player takes 1 hp of famine damage per turn,
HP reaching 0 dies ("you died"), otherwise the first drop prints
"you faint from hunger". HUNG starts at 200 and food restores
150 (clamped to 255). A sleep scroll sets SLP=3+RAND(3): each turn
the counter decrements and sleeping monsters skip their action
while it is above 0; descending resets SLP. The worn ring (RING
cell, 255 bare) adds its effect to every combat calculation:
protection +1 to the monster hit threshold, strength +2 to the
player damage base. Reading a teleport scroll rescatters the
player to a random room cell free of living monsters.

## Traps, regeneration and hunger warnings (phase 5)

Each level hides 1+RAND(2) traps (spawned last in the PRNG stream,
after items; first free of eight TRAPT slots, cell like the item
spawn, redrawn while it lands on the player): type 1 dart, type 2
trap door. Traps are invisible until sprung; a sprung trap renders
'^' (glyph priority: player, monsters, items, gold, traps, terrain).
Stepping on a trap cell (after gold/item pickup, before the monster
turn) fires it: a dart costs 1+RAND(6) hp ("a dart hits you"; death
at hp 0 via the usual death flag), a trap door drops the player one
level (DEPTH+1 + full regeneration, "you fell through a trap door",
no monster turn, exactly like descending). Traps stay armed.

The MTURN head now also regenerates: every fourth turn (TURN
counter) the player heals 1 hp up to MAXHP (never while dead), and
the hunger tick prints "you are starting to feel hungry" when HUNG
reaches 100 and "you feel weak with hunger" at 50 (both may be
overwritten by later monster actions in the same turn, as usual).

The old "auto best" behaviour of wield/wear (and "first item" of
quaff/read/zap/put-on/eat) was a documented deviation from Rogue
5.x; phase 7 replaced it with interactive letter selection (see
the "Interactive selection, drop and the score line" section).

## The amulet of Yendor and the win condition (phase 6)

At depth 26 the level has no stairs: the cell that would be the
stairs carries the amulet of Yendor instead (ITAB row 19, kind 8,
glyph '"', name "amulet of yendor"; stored in the first free ITMT
floor slot — ITMT is cleared in the GENMAP head so the slot is free;
the same KTH/PIR draws as the stairs are consumed, so the PRNG
stream is unchanged). The amulet never spawns as random loot
(item spawn draws RAND(19), i.e. rows 0..18 only). It packs, lists
and persists across levels like any other item.

'<' on the stairs ascends: DEPTH-1, GENMAP from the continuing
stream, "welcome to level N", no monster turn (mirroring '>').
From depth 1, '<' with the amulet in the pack wins: "you escaped
with the amulet of yendor", DFLG = 2, the frame renders and one
key warm-boots (the DDEATH path); without the amulet it prints
"there is nothing up there" (no turn). Off the stairs '<' prints
"you see no stairs here".

## Interactive selection, drop and the score line (phase 7)

The w/W/q/r/z/p/e commands no longer pick the best/first item
automatically: after the usual existence check ("you have no X",
no turn) the game prompts for a pack letter and the GETITEM loop
reads keys until a valid one arrives — a letter a..h whose slot
holds a non-empty item of the wanted kind executes the effect
(the kind is stashed in RAM across the BDOS poll, registers do
not survive it); invalid letters, empty slots and wrong-kind
slots are ignored and the prompt repeats; ESC cancels with
"never mind" and consumes no turn. The selected effect bodies are
unchanged from phases 3/3b; only the selection changed.

The new 'd' command drops: any packed kind is acceptable, the
item is written to the first free ITMT floor slot at (PX,PY) and
removed from the pack ("you dropped the <name>", a turn plus the
monster turn; an empty pack -> "you have nothing to drop", no
turn; a full floor -> "there is no room to drop that here", no
turn and no mutation). Dropping the wielded weapon, worn armour
or worn ring unequips it (WPN/ARMR/RING back to 255); a dropped
wand's WAUX charge cell is cleared, so a re-picked wand is fresh.

Death and win frames now end with a score line per the ROGUE
core-spec: the DDEATH path appends " score: N" (N = GOLDL, the
carried gold) after whatever death or win message is in the
buffer, so "you died... score: 1234" and "you escaped with the
amulet of yendor score: 0" both render on the final frame before
the one-key warm boot. MSG grew from 40 to 56 bytes for this
(all test-poked cells precede it in the layout, so no address
moved that the battery hardcodes).

## Descent and depth scaling (phase 4)

'>' checks the terrain under the player: on the stairs (code 5)
DEPTH is incremented and GENMAP rebuilds the whole level from the
continuing PRNG stream. HP/MAXHP/STRC/LVL/EXPL, carried gold, the
pack (INVT), the wielded weapon and the worn armour all persist
across the descent; the floor item slots are reinitialised. No
monster turn is consumed: the new level starts fresh. The status
line's F: shows the depth, and the 26-entry monster table already
scales spawns by depth (dmin..dmax), so deeper levels roll deeper
monsters with no further changes. '<' ascends the same way
(DEPTH-1, phase 6), and '>' at depth 26 finds no stairs to use.

## Level generation (deterministic)

Terrain codes: 0 void, 1 floor `.`, 2 wall `#`, 3 corridor `#,
4 door `+`, 5 stairs `>`. Nine room slots in a 3x3 grid (26x7
slot cells on the 78x21 map): slot 0 always present, slot s>=1
present unless RAND(8)==7; w=8+RAND(13), h=3+RAND(4), placed at
(col*26)+RAND(26-w), (band*7)+RAND(7-h); ring=wall, interior=floor.
Per present slot: horizontal link to the next present slot in the
band, then a vertical link if slot+3 is present; one COIN per link
picks the L-leg order. Corridor marking: void->corridor,
wall->door. Stairs and 4+RAND(5) gold piles (value 2+RAND(23)) at
random interior cells; the player starts at the centre of room 0.

PRNG (core-spec 6, normative): seed = (seed*25173 + 13849) mod
65536, RAND(n) = seed mod n, COIN = seed AND 1; seed from the CP/M
command tail. The same seed always builds the same dungeon, which
keeps the battery byte-exact.

## Memory and I/O layout

Image origin 0100h; `jmp START` then the RAM cells: SEED (2),
DEPTH, PX/PY, HP/MAXHP/STRC/LVL, EXPL (2), GOLDL (2), X1/Y1 and
T1/T2/T3 scratch, CNTM/RNUM/KTH/KCNT, link scratch (S1A/S1B,
LAX/LBX/LAY/LBY, VCX/HLY, RX/RY/RW/RH), SCR3/SCR4, GNUM, GOLDT
(10 piles x 3 bytes, 255 = removed), WPN/ARMR, ITMT (6 item
slots x 3 bytes, 255 = removed), INVT (8 pack bytes, 255 = empty),
RING (worn ring, 255 bare), SLP (sleep counter), HUNG (hunger,
boot 200), WAUX (8 wand-charge bytes, 255 = none), TURN (regen
counter), TRAPT (8 traps x (x,y,type,found), x = 255 absent),
ROOMT (9 rooms x 5 bytes),
print scratch, MSG (56), LB (112) and MAP (1638 = 21x78). Console
output is BDOS 2/9 with ESC sequences; input is BDOS 6 with
E=0FFh polls and the VI80 lone-ESC pushback idiom for arrows.

## Tests

`python3 tests/rogue_bare.py` (also in run_all as test_rog): a
bare-8080 battery of 51 cases that runs the real image on the
project's 8080 core with a BDOS stub. It includes a byte-exact
Python "twin" of the PRNG, map generator, movement, gold, all
phase-2 monster mechanics (spawn table, chase/wander AI, melee,
steal/drain specials, experience and levels, death) and the
phase-3 item mechanics (spawn/pickup, pack, wield/wear/quaff,
inventory, weapon/armour/ring combat effects, scroll read
(teleport/sleep), wand zap (charges, nearest target, kill),
ring put-on, food eat, hunger tick, famine fainting, descent),
compared frame-by-frame against the rendered output (seeds 1-7),
plus determinism, seed-from-tail, seed-cell vs twin, movement/
arrow/uppercase tests, monster-cell vs twin spawn checks, a greedy
gold-walk planner (seeds 1-12), a BFS monster-hunt combat script,
BFS loot-walk planners per item kind with wield/wear/quaff/read/
zap/put-on/eat/inventory scripts, a poke-driven level-up check
(EXPL at threshold), an explicit famine test (HUNG poked to 1),
a BFS stairs-walk descent script plus a loot-then-descend script
that proves the pack survives the descent,
a fastest-death search across 400 seeds, rest keys, no-stairs
message and warm-boot checks, plus the phase-5 tests: a BFS
trap-walk planner (darts: damage + discovered '^' + TRAPT cells
vs twin; trap doors: fall a level, DEPTH cell), a poke-driven
regeneration check (HP poked to 1, eight rests regen to 3),
explicit hunger-warning checks (HUNG poked to 101/51) and a
status-line E:exp check, plus the phase-6 tests: DEPTH poked to
25/26 at boot (the twin plans at that depth with LVL poked so the
deep monsters cannot hit) proving the amulet level generates and
packs byte-exactly with no stairs, a descend-to-26 script, an
INVT-poked amulet proving '<' at depth 1 wins (DFLG = 2, win
message, frame vs twin), a descend-then-ascend round trip to
"welcome to level 1", and the two '<' refusals (off stairs, top
without the amulet), plus the phase-7 tests: a letter-selection
script (invalid keys ignored, then the letter consumes), an
ESC-cancel selection (with the follow-up key GETK's lone-ESC
pushback needs), a drop script with INVT/ITMT cells checked
against the twin (and unequip on drop), and an empty-pack drop
refusal; the score line is asserted by the death-screen and win
tests against the twin. The no-room drop refusal is not
runtime-tested (boot ITMT pokes are wiped by the GENMAP clear and
the floor cannot naturally fill six slots); it is covered by
inspection and the twin.
