#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""rogue_bare - bare-8080 battery for the ROG80.COM Rogue game (Phase 0/1).

Assembles ROG80.COM from tools/rogcp.asm, runs it under a flat-memory
8080 harness with a minimal BDOS stub (console output via fns 2/9, direct
console input via fn 6), feeds it keystrokes, and asserts on the rendered
frames.

The battery carries a Python "twin" that mirrors the game's semantics
exactly: the same NORMATIVE PRNG (core-spec 6: seed = seed*25173+13849
mod 65536, RAND(n) = seed mod n), the same nine-room map generation, the
same movement and gold-pickup rules. Scripted tests replay keys through
both the twin and the real game and require the rendered grid, message
and status lines to match the twin's expectation.

IMPORTANT (sandbox gotcha): never assign memory with bytearray slice
assignment (`mem[a:b] = data`) - this sandbox's Python corrupts
unrelated memory on slice assignment. Always use fill()/poke().
"""
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

from cpmw.i8080 import I8080                      # noqa: E402
from tools.asm80 import Assembler                  # noqa: E402

ROG_ASM = os.path.join(ROOT, "tools", "rogcp.asm")
BDOS_RET = 0xF000
CR, LF = 0x0D, 0x0A
ESC = 0x1B

MW, MH = 78, 21
GTAB = " .##+>"


def fill(mem, start, data):
    for i, v in enumerate(data):
        mem[(start + i) & 0xFFFF] = v & 0xFF


# ===========================================================================
# The twin: a byte-exact semantic mirror of rogcp.asm (Phase 0/1)
# ===========================================================================
# Monster table: [dmin,dmax,hp,arm,hit,dmg,exp,special] x 26, types a..z
# special: 0 none, 1 steal, 2 drain, 3 randwalk (mirrors rogcp.asm MTAB)
MTAB = [
    (4, 7, 8, 13, 1, 3, 4, 0),      # a aquator
    (1, 4, 2, 12, 0, 2, 1, 3),      # b bat (randwalk)
    (5, 12, 10, 13, 2, 5, 6, 0),    # c centaur
    (22, 26, 30, 18, 6, 14, 40, 0),  # d dragon
    (1, 3, 2, 9, 0, 2, 1, 0),      # e emu
    (7, 13, 12, 14, 2, 6, 7, 0),   # f flytrap
    (16, 26, 25, 17, 5, 12, 22, 0),  # g griffin
    (1, 5, 5, 10, 1, 4, 2, 0),     # h hobgoblin
    (18, 26, 24, 17, 5, 11, 20, 0),  # i stalker
    (1, 3, 2, 8, 0, 2, 1, 0),      # j jackal
    (1, 3, 4, 8, 0, 3, 1, 0),      # k kobold
    (3, 8, 3, 12, 0, 1, 3, 1),     # l leprechaun (steal)
    (4, 9, 6, 13, 1, 3, 4, 0),     # m mimic
    (5, 10, 5, 12, 1, 3, 5, 1),    # n nymph (steal)
    (1, 4, 5, 9, 1, 4, 2, 0),      # o orc
    (10, 16, 12, 14, 2, 6, 8, 0),  # p phantom
    (8, 14, 10, 14, 2, 6, 8, 0),   # q quasit
    (6, 12, 8, 13, 2, 5, 5, 2),    # r rattlesnake (drain)
    (1, 6, 3, 10, 0, 3, 1, 0),     # s snake
    (8, 16, 15, 14, 3, 7, 9, 0),   # t troll
    (12, 20, 18, 15, 3, 8, 12, 0),  # u umber hulk
    (14, 22, 20, 16, 4, 9, 15, 0),  # v vampire
    (14, 22, 14, 15, 3, 7, 11, 0),  # w wraith
    (16, 26, 22, 16, 4, 10, 18, 0),  # x xorn
    (10, 18, 16, 15, 3, 8, 12, 0),  # y yeti
    (2, 8, 8, 11, 1, 5, 4, 0),     # z zombie
]
W8 = [(-1, 0), (1, 0), (-1, -1), (1, -1),
      (-1, 1), (1, 1), (0, -1), (0, 1)]   # wander steps (rogcp.asm W8)
MNAMES = ["aquator", "bat", "centaur", "dragon", "emu", "flytrap", "griffin",
         "hobgoblin", "stalker", "jackal", "kobold", "leprechaun", "mimic",
         "nymph", "orc", "phantom", "quasit", "rattlesnake", "snake", "troll",
         "umber hulk", "vampire", "wraith", "xorn", "yeti", "zombie"]

# Phase 3: items (rogcp.asm ITAB/ITN, exact)
ITAB = [
    (1, 0, 1), (1, 1, 3), (1, 2, 5),              # mace, long sword, two-handed
    (2, 2, 0), (2, 3, 0), (2, 4, 0),              # leather, ring, scale
    (2, 5, 0), (2, 6, 0), (2, 7, 0),              # chain, banded, plate
    (3, 1, 0), (3, 2, 0), (3, 3, 0),              # heal, extra heal, strength
    (4, 1, 0), (4, 2, 0),                         # teleport, sleep
    (5, 1, 0), (5, 2, 0),                         # drain life, fire bolts
    (6, 1, 0), (6, 2, 0),                         # protection, strength rings
    (7, 1, 0),                                    # food ration
    (8, 0, 0),                                    # amulet of yendor (Phase 6)
]
INAMES = ["mace", "long sword", "two-handed sword",
          "leather armour", "ring mail", "scale mail",
          "chain mail", "banded mail", "plate mail",
          "potion of healing", "potion of extra healing",
          "potion of strength",
          "scroll of teleportation", "scroll of sleep",
          "wand of drain life", "wand of fire bolts",
          "ring of protection", "ring of strength",
          "food ration", "amulet of yendor"]
GLYPH = {1: ")", 2: "[", 3: "!", 4: "?", 5: "/", 6: "=", 7: "%", 8: "\""}


class Twin:
    def __init__(self, seed=1, depth=1):
        self.seed = seed & 0xFFFF
        self.depth = depth
        self.px = self.py = 0
        self.hp = 12
        self.maxhp = 12
        self.strc = 16
        self.lvl = 1
        self.exp = 0
        self.gold = 0
        self.dead = False
        self.map = [[0] * MW for _ in range(MH)]
        self.slot_rooms = {}                 # slot -> (x,y,w,h)
        self.goldt = []                     # [(x,y,val), ...]
        self.mon = []                        # [[type,hp,x,y], ...]
        self.wpn = -1                       # wielded weapon type (-1 = none)
        self.arm = -1                       # worn armour type (-1 = none)
        self.pack = [None] * 8              # 8 pack slots, None = empty
        self.aux = [255] * 8                # WAUX mirror: wand charges
        self.ring = -1                     # worn ring type (-1 = none)
        self.slp = 0                        # frozen-monster turns (scroll)
        self.hung = 200                     # hunger counter (0 = starving)
        self.turn = 0                       # turn counter (Phase 5 regen)
        self.traps = []                     # [[x,y,type,found], ...]
        self.inv = False                    # inventory screen showing
        self.pending = None                 # Phase 7: command awaiting a pack letter
        self.scored = False                 # Phase 7: score line appended once
        self.items = [None] * 6              # floor slots [type,x,y]
        self.msg = "Welcome to the Dungeons of Doom!"
        self.genmap()

    # ---- PRNG (core-spec 6, normative) ----
    def rnd(self):
        self.seed = (self.seed * 25173 + 13849) & 0xFFFF
        return self.seed

    def rand(self, n):
        s = self.rnd()
        if n == 0:                          # MOD16 divisor 0: remainder DE
            return s & 0xFF
        return s % n

    def coin(self):
        return self.rnd() & 1

    # ---- level generation (rogcp.asm GENMAP, exact) ----
    def genmap(self):
        for s in range(9):
            if s > 0 and self.rand(8) == 7:
                continue
            w = 8 + self.rand(13)
            h = 3 + self.rand(4)
            x = (s % 3) * 26 + self.rand(26 - w)
            y = (s // 3) * 7 + self.rand(7 - h)
            self.slot_rooms[s] = (x, y, w, h)
            for iy in range(y, y + h):
                for ix in range(x, x + w):
                    ring = (ix == x or ix == x + w - 1 or
                            iy == y or iy == y + h - 1)
                    self.map[iy][ix] = 2 if ring else 1

        def mark(x, y):
            t = self.map[y][x]
            if t == 0:
                self.map[y][x] = 3
            elif t == 2:
                self.map[y][x] = 4

        def hline(x1, x2, y):
            if x1 <= x2:
                for x in range(x1, x2 + 1):
                    mark(x, y)
            else:
                for x in range(x1, x2 - 1, -1):
                    mark(x, y)

        def vline(x, y1, y2):
            if y1 <= y2:
                for y in range(y1, y2 + 1):
                    mark(x, y)
            else:
                for y in range(y1, y2 - 1, -1):
                    mark(x, y)

        def link_h(a, b):
            ax, ay, aw, ah = self.slot_rooms[a]
            bx, by, bw, bh = self.slot_rooms[b]
            lay, lby = ay + ah // 2, by + bh // 2
            lax, lbx = ax + aw - 1, bx
            if self.coin():
                hline(lax, lbx, lay)
                vline(lbx, lay, lby)
            else:
                vline(lax, lay, lby)
                hline(lax, lbx, lby)

        def link_v(a, b):
            ax, ay, aw, ah = self.slot_rooms[a]
            bx, by, bw, bh = self.slot_rooms[b]
            lax, lbx = ax + aw // 2, bx + bw // 2
            lay, lby = ay + ah - 1, by
            if self.coin():
                hline(lax, lbx, lay)
                vline(lbx, lay, lby)
            else:
                vline(lax, lay, lby)
                hline(lax, lbx, lby)

        for s in range(9):
            if s not in self.slot_rooms:
                continue
            band_end = (s // 3) * 3 + 2
            t = s + 1
            while t <= band_end:
                if t in self.slot_rooms:
                    link_h(s, t)
                    break
                t += 1
            if s + 3 <= 8 and (s + 3) in self.slot_rooms:
                link_v(s, s + 3)

        # stairs (Phase 6: at depth 26 the amulet of Yendor lies here
        # instead - first free floor slot, rogcp.asm GMS1/GMA1 block)
        rooms = sorted(self.slot_rooms)
        if len(rooms) > 1:
            kth = 1 + self.rand(len(rooms) - 1)
        else:
            kth = 0
        self._cell_in(rooms[kth])
        if self.depth == 26:
            slot = next((i for i, s in enumerate(self.items)
                         if s is None), None)
            if slot is not None:
                self.items[slot] = [19, self.px_, self.py_]
        else:
            self.map[self.py_][self.px_] = 5

        # gold
        n = 4 + self.rand(5)
        for _ in range(n):
            kth = self.rand(len(rooms))
            self._cell_in(rooms[kth])
            self.goldt.append((self.px_, self.py_, 2 + self.rand(23)))

        # player: centre of room 0 (slot 0 is always present)
        rx, ry, rw, rh = self.slot_rooms[0]
        self.px = rx + rw // 2
        self.py = ry + rh // 2

        # monsters: 2+RAND(3) spawns (rogcp.asm GMMP block, exact)
        n = 2 + self.rand(3)
        for _ in range(n):
            elig = [t for t in range(26)
                    if MTAB[t][0] <= self.depth <= MTAB[t][1]]
            t = elig[self.rand(len(elig))]
            while True:
                kth = self.rand(len(rooms))
                rx, ry, rw, rh = self.slot_rooms[rooms[kth]]
                x = rx + 1 + self.rand(rw - 2)
                y = ry + 1 + self.rand(rh - 2)
                if (x, y) != (self.px, self.py):
                    break
            self.mon.append([t, MTAB[t][2], x, y])

        # items: 1+RAND(3) spawns (rogcp.asm GMIP block, exact)
        n = 1 + self.rand(3)
        for _ in range(n):
            t = self.rand(19)
            slot = next((i for i, s in enumerate(self.items)
                         if s is None), None)
            if slot is None:
                continue
            while True:
                kth = self.rand(len(rooms))
                rx, ry, rw, rh = self.slot_rooms[rooms[kth]]
                x = rx + 1 + self.rand(rw - 2)
                y = ry + 1 + self.rand(rh - 2)
                if (x, y) != (self.px, self.py):
                    break
            self.items[slot] = [t, x, y]
        # traps: 1+RAND(2) spawns (rogcp.asm TRP1 block, exact)
        n = 1 + self.rand(2)
        for _ in range(n):
            t = 1 + self.rand(2)
            while True:
                kth = self.rand(len(rooms))
                rx, ry, rw, rh = self.slot_rooms[rooms[kth]]
                x = rx + 1 + self.rand(rw - 2)
                y = ry + 1 + self.rand(rh - 2)
                if (x, y) != (self.px, self.py):
                    break
            self.traps.append([x, y, t, 0])

    px_ = py_ = 0

    def _cell_in(self, slot):
        rx, ry, rw, rh = self.slot_rooms[slot]
        self.px_ = rx + 1 + self.rand(rw - 2)
        self.py_ = ry + 1 + self.rand(rh - 2)

    # ---- monster helpers ----
    def monster_at(self, x, y):
        for m in self.mon:
            if m[1] > 0 and m[2] == x and m[3] == y:
                return m
        return None

    def _mfree(self, x, y):
        if self.map[y][x] in (0, 2):
            return False
        if self.monster_at(x, y) is not None:
            return False
        return (x, y) != (self.px, self.py)

    def mturn(self):
        # Phase 5 regen (rogcp.asm MTR1, exact): every 4th turn
        self.turn = (self.turn + 1) & 0xFF
        if (self.turn % 4 == 0 and not self.dead
                and self.hp < self.maxhp):
            self.hp += 1
        # Phase 3b head (rogcp.asm MTSH/MTSF/MTSL, exact)
        if self.hung > 0:
            self.hung -= 1
            if self.hung == 100:                    # Phase 5 warnings
                self.msg = "you are starting to feel hungry"
            elif self.hung == 50:
                self.msg = "you feel weak with hunger"
        else:
            self.hp -= 1
            if self.hp == 0:
                self.dead = True
                self.msg = "you died"
            else:
                self.msg = "you faint from hunger"
        if self.slp > 0:
            self.slp -= 1
            if self.slp > 0:
                return               # monsters still asleep: skip
        for m in self.mon:
            if m[1] == 0:
                continue
            t, hp, mx, my = m
            row = MTAB[t]
            ddx = self.px - mx
            ddy = self.py - my
            if abs(ddx) <= 1 and abs(ddy) <= 1 and (ddx or ddy):
                # attack (rogcp.asm MTATT, exact RNG order)
                roll = 1 + self.rand(20) + row[4]
                ac = 0 if self.arm == -1 else ITAB[self.arm][1]
                if (self.ring != -1 and ITAB[self.ring][0] == 6
                        and ITAB[self.ring][1] == 1):
                    ac += 1                     # ring of protection (MTAR)
                if roll < 10 + self.lvl + ac:
                    self.msg = "the %s misses" % MNAMES[t]
                    continue
                dmg = 1 + self.rand(row[5])
                if row[7] == 1:              # steal
                    self.gold = 0
                    m[1] = 0
                    self.msg = "the %s stole your gold" % MNAMES[t]
                    continue
                self.hp -= dmg
                if self.hp <= 0:
                    self.hp = 0
                    self.dead = True
                    self.msg = "you died"
                elif row[7] == 2:            # drain
                    self.strc = max(1, self.strc - 1)
                    self.msg = "you feel weaker now"
                else:
                    self.msg = "the %s hits" % MNAMES[t]
                continue
            # move (rogcp.asm MTMOV, exact)
            dx = (self.px > mx) - (self.px < mx)
            dy = (self.py > my) - (self.py < my)
            if row[7] == 3 and self.coin() == 0:
                w = W8[self.rand(8)]
                nx, ny = mx + w[0], my + w[1]
                if 0 <= nx < MW and 0 <= ny < MH and self._mfree(nx, ny):
                    m[2], m[3] = nx, ny
            else:
                for sx, sy in ((dx, dy), (dx, 0), (0, dy)):
                    if sx == 0 and sy == 0:
                        continue
                    nx, ny = mx + sx, my + sy
                    if 0 <= nx < MW and 0 <= ny < MH and self._mfree(nx, ny):
                        m[2], m[3] = nx, ny
                        break

    def pattack(self, m):
        t = m[0]
        row = MTAB[t]
        name = MNAMES[t]
        whit = 0 if self.wpn == -1 else ITAB[self.wpn][1]
        wdmg = 0 if self.wpn == -1 else ITAB[self.wpn][2]
        if (self.ring != -1 and ITAB[self.ring][0] == 6
                and ITAB[self.ring][1] == 2):
            wdmg += 2                           # ring of strength (PAD)
        roll = 1 + self.rand(20) + self.lvl + whit
        if roll < row[3]:
            self.msg = "you miss the %s" % name
        else:
            dmg = 1 + self.rand(self.strc // 2 + wdmg)
            m[1] -= dmg
            if m[1] <= 0:
                m[1] = 0
                self.msg = "you killed the %s" % name
                self.exp += row[6]
                if self.exp >= self.lvl * 10:
                    self.lvl += 1
                    self.maxhp += 2
                    self.hp = self.maxhp
                    self.msg = "you feel stronger now"
            else:
                self.msg = "you hit the %s" % name
        self.mturn()

    # ---- turn semantics ----
    KEYS = {
        "h": (-1, 0), "l": (1, 0), "k": (0, -1), "j": (0, 1),
        "y": (-1, -1), "u": (1, -1), "b": (-1, 1), "n": (1, 1),
    }

    def apply(self, key):
        """One keystroke (wrapper: appends the score line at death).
        Returns True if the game consumed a turn."""
        r = self._apply(key)
        if self.dead and not self.scored:
            self.msg = (self.msg or "") + " score: %d" % self.gold
            self.scored = True
        return r

    def _apply(self, key):
        """One keystroke. Returns True if the game consumed a turn."""
        if self.dead:
            return True
        if self.inv:                       # any key dismisses (DINV GETK)
            self.inv = False
            return False
        if len(key) == 3 and key[0] == "\x1b" and key[1] == "[":
            key = {"A": "k", "B": "j", "C": "l",
                   "D": "h"}.get(key[2], key)   # ANSI arrows (GETK)
        k = key.lower()
        if k == "q" and key == "Q":
            return True
        if k in (".", " ", "s"):
            self.mturn()
            return True
        if k == ">":
            if self.map[self.py][self.px] == 5:   # on the stairs: descend
                self.depth += 1
                self.map = [[0] * MW for _ in range(MH)]
                self.slot_rooms = {}
                self.goldt = []
                self.mon = []
                self.items = [None] * 6
                self.traps = []                   # GMMX re-inits traps
                self.slp = 0                     # GMMX resets SLP
                self.genmap()                    # PRNG stream continues
                self.msg = "welcome to level %d" % self.depth
            else:
                self.msg = "you see no stairs here"
            return True
        if k == "<":                     # Phase 6: ascend (DASCEND)
            if self.map[self.py][self.px] == 5:   # on the stairs
                if self.depth == 1:
                    if 19 in [t for t in self.pack if t is not None]:
                        # escaped with the amulet: win (DFLG=2, DDEATH)
                        self.msg = ("you escaped with the amulet "
                                    "of yendor")
                        self.dead = True
                    else:
                        self.msg = "there is nothing up there"
                else:
                    self.depth -= 1
                    self.map = [[0] * MW for _ in range(MH)]
                    self.slot_rooms = {}
                    self.goldt = []
                    self.mon = []
                    self.items = [None] * 6
                    self.traps = []
                    self.slp = 0
                    self.genmap()                # PRNG stream continues
                    self.msg = "welcome to level %d" % self.depth
            else:
                self.msg = "you see no stairs here"
            return True
        if key == "i":                      # inventory: no turn
            self.inv = True
            # DINV writes each pack line into MSG: the last line leaks
            # into the next frame's message row
            line = None
            for j, t in enumerate(self.pack):
                if t is not None:
                    line = "%c) %s" % (ord("a") + j, INAMES[t])
            if line is not None:
                self.msg = line
            return False
        if self.pending:                # Phase 7: selection key
            cmd = self.pending
            if key == "\x1b":           # ESC cancels (DNEVER)
                self.pending = None
                self.msg = "never mind"
                return False
            if len(key) == 1 and "a" <= key <= "h":
                j = ord(key) - ord("a")
                t = self.pack[j]
                want = {"w": 1, "W": 2, "q": 3, "r": 4, "z": 5,
                        "p": 6, "e": 7, "d": None}[cmd]
                if t is not None and (want is None
                                      or ITAB[t][0] == want):
                    self.pending = None
                    return self._execute(cmd, j)
            return False                # ignored: still pending
        if key == "w":                  # wield (letter selection)
            if not any(t is not None and ITAB[t][0] == 1
                       for t in self.pack):
                self.msg = "you have no weapon"
                return False
            self.pending = "w"
            return False
        if key == "W":                  # wear (letter selection)
            if not any(t is not None and ITAB[t][0] == 2
                       for t in self.pack):
                self.msg = "you have no armour"
                return False
            self.pending = "W"
            return False
        if key == "q":                  # quaff (letter selection)
            if not any(t is not None and ITAB[t][0] == 3
                       for t in self.pack):
                self.msg = "you have no potion"
                return False
            self.pending = "q"
            return False
        if key == "r":                  # read (letter selection)
            if not any(t is not None and ITAB[t][0] == 4
                       for t in self.pack):
                self.msg = "you have no scroll"
                return False
            self.pending = "r"
            return False
        if key == "z":                  # zap (letter selection)
            if not any(t is not None and ITAB[t][0] == 5
                       for t in self.pack):
                self.msg = "you have no wand"
                return False
            self.pending = "z"
            return False
        if key == "p":                  # put on (letter selection)
            if not any(t is not None and ITAB[t][0] == 6
                       for t in self.pack):
                self.msg = "you have no ring"
                return False
            self.pending = "p"
            return False
        if key == "e":                  # eat (letter selection)
            if not any(t is not None and ITAB[t][0] == 7
                       for t in self.pack):
                self.msg = "you have no food"
                return False
            self.pending = "e"
            return False
        if key == "d":                  # drop (letter selection)
            if all(t is None for t in self.pack):
                self.msg = "you have nothing to drop"
                return False
            self.pending = "d"
            return False
        if k in self.KEYS:
            dx, dy = self.KEYS[k]
            nx, ny = self.px + dx, self.py + dy
            m = self.monster_at(nx, ny)
            if m is not None:
                self.pattack(m)             # bump-attack: a turn
                return True
            t = self.map[ny][nx]
            if t in (0, 2):
                return False               # blocked: no turn
            self.px, self.py = nx, ny
            for i, (gx, gy, gv) in enumerate(self.goldt):
                if gx == self.px and gy == self.py:
                    self.gold += gv
                    self.goldt.pop(i)
                    self.msg = "you found %d gold" % gv
                    break
            for i, s in enumerate(self.items):      # floor item here?
                if s is not None and (s[1], s[2]) == (self.px, self.py):
                    slot = next((j for j, t in enumerate(self.pack)
                                 if t is None), None)
                    if slot is None:
                        self.msg = "your pack is full"
                    else:
                        self.pack[slot] = s[0]
                        if ITAB[s[0]][0] == 5:   # wand: charges (TIADD)
                            self.aux[slot] = 4 + self.rand(5)
                        self.items[i] = None
                        self.msg = "you found a %s" % INAMES[s[0]]
                    break
            # Phase 5 traps (rogcp.asm TRIG, exact): first match fires
            for tr in self.traps:
                if tr[0] == self.px and tr[1] == self.py:
                    tr[3] = 1                      # discovered
                    if tr[2] == 1:                 # dart
                        dmg = 1 + self.rand(6)
                        self.hp -= dmg
                        if self.hp <= 0:
                            self.hp = 0
                            self.dead = True
                            self.msg = "you died"
                        else:
                            self.msg = "a dart hits you"
                    else:                          # trap door: fall
                        self.depth += 1
                        self.map = [[0] * MW for _ in range(MH)]
                        self.slot_rooms = {}
                        self.goldt = []
                        self.mon = []
                        self.items = [None] * 6
                        self.traps = []
                        self.slp = 0
                        self.genmap()
                        self.msg = "you fell through a trap door"
                        return True                # no monster turn
                    break
            self.mturn()
            return True
        return False


    # ---- Phase 7: execute a selected command on pack slot idx ----
    # (the old "first/best" bodies, now keyed by the selected letter)
    def _execute(self, cmd, idx):
        t = self.pack[idx]
        if cmd == "w":
            self.wpn = t
            self.msg = "you are wielding the %s" % INAMES[t]
            self.mturn()
            return True
        if cmd == "W":
            self.arm = t
            self.msg = "you are wearing the %s" % INAMES[t]
            self.mturn()
            return True
        if cmd == "q":
            code = ITAB[t][1]
            self.pack[idx] = None
            if code == 1:
                self.hp = min(self.maxhp, self.hp + 1 + self.rand(8))
                self.msg = "you feel better now"
            elif code == 2:
                r = 1 + self.rand(16)
                self.maxhp += 1
                self.hp = min(self.maxhp, self.hp + r)
                self.msg = "you feel much better now"
            else:
                self.strc += 1
                self.msg = "you feel strong"
            self.mturn()
            return True
        if cmd == "r":
            code = ITAB[t][1]
            self.pack[idx] = None
            if code == 1:
                # teleport (DRE4): free of a LIVING monster only
                rooms = sorted(self.slot_rooms)
                while True:
                    kth = self.rand(len(rooms))
                    rx, ry, rw, rh = self.slot_rooms[rooms[kth]]
                    x = rx + 1 + self.rand(rw - 2)
                    y = ry + 1 + self.rand(rh - 2)
                    if self.monster_at(x, y) is None:
                        break
                self.px, self.py = x, y
                self.msg = "you feel a wrenching sensation"
            else:
                self.slp = 3 + self.rand(3)
                self.msg = "the monsters fall asleep"
            self.mturn()
            return True
        if cmd == "z":
            # nearest living monster, manhattan, first-slot wins ties
            best = bd = None
            for mm in self.mon:
                if mm[1] <= 0:
                    continue
                d = abs(mm[2] - self.px) + abs(mm[3] - self.py)
                if best is None or d < bd:
                    best, bd = mm, d
            if best is None:
                self.msg = "your wand fizzles"
                self.mturn()
                return True
            self.aux[idx] -= 1
            if ITAB[t][1] == 1:
                dmg = 1 + self.rand(8)
            else:
                dmg = 2 + self.rand(16)
            best[1] -= dmg
            if best[1] <= 0:
                best[1] = 0
                self.msg = "you destroyed the %s" % MNAMES[best[0]]
                self.exp += MTAB[best[0]][6]
                if self.exp >= self.lvl * 10:
                    self.lvl += 1
                    self.maxhp += 2
                    self.hp = self.maxhp
                    self.msg = "you feel stronger now"
            else:
                self.msg = "your wand hits the %s" % MNAMES[best[0]]
            if self.aux[idx] == 0:          # empty wand: removed (DZ7)
                self.pack[idx] = None
                self.aux[idx] = 255
            self.mturn()
            return True
        if cmd == "p":
            self.ring = t
            self.pack[idx] = None
            self.msg = "you put on the %s" % INAMES[self.ring]
            self.mturn()
            return True
        if cmd == "e":
            self.pack[idx] = None
            self.hung = min(255, self.hung + 150)
            self.msg = "that tasted delicious"
            self.mturn()
            return True
        if cmd == "d":                      # drop (Phase 7: DDROP)
            slot = next((i for i, s in enumerate(self.items)
                         if s is None), None)
            if slot is None:                # no free floor slot
                self.msg = "there is no room to drop that here"
                return False                # no turn (DDPNR)
            self.items[slot] = [t, self.px, self.py]
            self.pack[idx] = None
            if ITAB[t][0] == 5:             # a dropped wand loses charges
                self.aux[idx] = 255
            if self.wpn == t:               # unequip checks
                self.wpn = -1
            if self.arm == t:
                self.arm = -1
            if self.ring == t:
                self.ring = -1
            self.msg = "you dropped the %s" % INAMES[t]
            self.mturn()
            return True
        return False

    # ---- expected render ----
    def grid(self):
        """21 rows x 78 chars, glyph priority player, monsters, gold, terrain."""
        gold_at = {(gx, gy) for gx, gy, _ in self.goldt}
        rows = []
        for y in range(MH):
            row = []
            for x in range(MW):
                if (x, y) == (self.px, self.py):
                    row.append("@")
                else:
                    m = self.monster_at(x, y)
                    if m is not None:
                        row.append(chr(97 + m[0]))
                    elif any(s is not None and (s[1], s[2]) == (x, y)
                             for s in self.items):
                        t = next(s[0] for s in self.items
                                 if s is not None and (s[1], s[2]) == (x, y))
                        row.append(GLYPH[ITAB[t][0]])
                    elif (x, y) in gold_at:
                        row.append(",")
                    elif any(tr[3] and (tr[0], tr[1]) == (x, y)
                             for tr in self.traps):
                        row.append("^")
                    else:
                        row.append(GTAB[self.map[y][x]])
            rows.append("".join(row))
        return rows

    def status(self):
        return "F:%d H:%d/%d S:%d G:%d L:%d E:%d" % (
            self.depth, self.hp, self.maxhp, self.strc, self.gold,
            self.lvl, self.exp)


# ===========================================================================
# Harness
# ===========================================================================
class FlatBus:
    def __init__(self):
        self.mem = bytearray(0x10000)
        self.out = bytearray()
        self.keys = []
        self.starved = False

    def read_mem(self, p):
        return self.mem[p & 0xFFFF]

    def write_mem(self, p, v):
        self.mem[p & 0xFFFF] = v & 0xFF

    def port_in(self, p):
        return 0

    def port_out(self, p, v):
        pass

    def poke(self, start, data):
        fill(self.mem, start, data)


class BDOS:
    """Minimal BDOS: fns 2, 9 (output) and 6 (direct console I/O)."""

    def __init__(self, bus):
        self.bus = bus

    def call(self, cpu):
        fn = cpu.c
        bus = self.bus
        if fn == 2:
            bus.out.append(cpu.e)
        elif fn == 9:
            p = cpu.de
            while True:
                c = bus.mem[p & 0xFFFF]
                if c == 0x24:
                    break
                bus.out.append(c)
                p += 1
        elif fn == 6:
            if cpu.e == 0xFF:                 # input poll
                if bus.keys:
                    cpu.a = bus.keys.pop(0)
                else:
                    cpu.a = 0
            else:
                bus.out.append(cpu.e)
        else:
            cpu.a = 0xFF
        return None


def run_cpu(cpu, bus, bdos, max_steps=3_000_000, starve=300):
    cpu.halted = False
    steps = 0
    empty_polls = 0
    bus.starved = False
    while True:
        if cpu.pc == BDOS_RET:
            fn = cpu.c
            had_keys = bool(bus.keys)
            if had_keys:
                empty_polls = 0
            bdos.call(cpu)
            cpu.step()
            steps += 1
            if fn == 6 and cpu.e == 0xFF and not had_keys:
                empty_polls += 1
                if empty_polls > starve:
                    bus.starved = True
                    break
            continue
        if cpu.halted or cpu.pc == 0:
            break
        cpu.step()
        steps += 1
        if steps > max_steps:
            raise RuntimeError("runaway execution at pc=0x%04X" % cpu.pc)
    return steps


_IMAGE = None
_SYMS = None


def image():
    global _IMAGE
    if _IMAGE is None:
        asm = Assembler()
        asm.assemble(ROG_ASM, 0x0100)
        lo, flat = asm.flat()
        _IMAGE = flat
    return _IMAGE


def symbols():
    """Assemble once and return the symbol table (name -> address)."""
    global _SYMS
    if _SYMS is None:
        asm = Assembler()
        asm.assemble(ROG_ASM, 0x0100)
        _SYMS = asm.symbols
    return _SYMS


class PokedBDOS(BDOS):
    """BDOS that pokes RAM cells at its FIRST call: by then the boot
    code has run, so boot-initialised cells (HUNG, EXPL, ...) can be
    overridden without the boot init clobbering the poke."""

    def __init__(self, bus, patches):
        super().__init__(bus)
        self._patches = patches or {}
        self._done = False

    def call(self, cpu):
        if not self._done:
            for addr, byte in self._patches.items():
                self.bus.mem[addr] = byte
            self._done = True
        return super().call(cpu)


def run_game_poked(script, tail="", patches=None, max_steps=3_000_000):
    """run_game with RAM cells poked after boot (at the first BDOS
    call). patches: dict addr -> byte."""
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(0x0100, image())
    tl = tail.encode()
    bus.poke(0x0080, bytes([len(tl)]) + tl)
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = 0x0100
    keys = []
    for s in script:
        keys.extend(ord(c) for c in s)
    bus.keys = keys
    bdos = PokedBDOS(bus, patches)
    run_cpu(cpu, bus, bdos, max_steps=max_steps)
    return (bytes(bus.out).decode("latin-1"), cpu.pc, bus.starved, bus)


def run_game(script, tail="", max_steps=3_000_000):
    """Run ROG80 with `script` keystrokes and a decimal seed tail."""
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(0x0100, image())
    tl = tail.encode()
    bus.poke(0x0080, bytes([len(tl)]) + tl)
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = 0x0100
    keys = []
    for s in script:
        keys.extend(ord(c) for c in s)
    bus.keys = keys
    bdos = BDOS(bus)
    run_cpu(cpu, bus, bdos, max_steps=max_steps)
    return (bytes(bus.out).decode("latin-1"), cpu.pc, bus.starved, bus)


# ===========================================================================
# Transcript parsing
# ===========================================================================
FRAME_RE = re.compile(rb"\x1b\[(\d+);1H")


def frames(text):
    """Split the transcript into frames: dicts {row: text, 'msg':, 'stat':}.

    A frame starts when playfield row 2 is written (rows are emitted 2..22,
    then the message row 1, then the status row 24).
    """
    out = []
    cur = None
    pos = 0
    b = text.encode("latin-1")
    for m in FRAME_RE.finditer(b):
        row = int(m.group(1))
        if row == 2:
            if cur:
                out.append(cur)
            cur = {"msg": None, "stat": None}
        if cur is None:
            continue
        end = b.find(b"\x1b", m.end())
        seg = b[m.end():end if end != -1 else len(b)]
        seg = seg.split(b"\x1b[K")[0].decode("latin-1")
        if row == 1:
            cur["msg"] = seg
        elif row == 24:
            cur["stat"] = seg
        else:
            cur[row] = seg
    if cur:
        out.append(cur)
    return out


def grid_of(frame):
    return [frame[r] for r in range(2, 23)]


# ===========================================================================
# Tests
# ===========================================================================
class RogueBare(unittest.TestCase):
    maxDiff = None

    def run_and_twin(self, script, seed=1, max_steps=3_000_000):
        tail = str(seed)
        text, pc, starved, bus = run_game(script, tail, max_steps)
        tw = Twin(seed)
        for k in script:
            tw.apply(k)
        return text, pc, starved, tw, bus

    def assert_frame_matches(self, text, tw, msg=None):
        frs = frames(text)
        self.assertTrue(frs, "no frames rendered")
        fr = frs[-1]
        got = grid_of(fr)
        want = tw.grid()
        self.assertEqual(len(got), len(want), msg)
        for y, (g, w) in enumerate(zip(got, want)):
            self.assertEqual(g, w, "%s row %d" % (msg or "", y))
        self.assertEqual(fr["stat"], tw.status(),
                        "%s status" % (msg or ""))
        if tw.msg:
            self.assertEqual(fr["msg"], tw.msg, "%s message" % (msg or ""))

    # ------------------------------------------------------------ Phase 0
    def test_boot_frame(self):
        text, pc, starved, tw, bus = self.run_and_twin([])
        self.assertTrue(starved)
        self.assertIn("Welcome to the Dungeons of Doom!", text)
        fr = frames(text)[-1]
        g = "".join(grid_of(fr))
        self.assertIn("#", g)
        self.assertIn("@", g)
        self.assertIn(">", g)
        self.assertEqual(fr["stat"], "F:1 H:12/12 S:16 G:0 L:1 E:0")

    def test_twin_map_seed1(self):
        text, pc, starved, tw, bus = self.run_and_twin([], seed=1)
        self.assert_frame_matches(text, tw, msg="seed 1")

    def test_twin_map_many_seeds(self):
        for seed in range(2, 8):
            text, pc, starved, tw, bus = self.run_and_twin([], seed=seed)
            self.assert_frame_matches(text, tw, msg="seed %d" % seed)

    def test_determinism(self):
        a = run_game([], tail="42")
        b = run_game([], tail="42")
        self.assertEqual(a[0], b[0])

    def test_default_seed_is_one(self):
        no_tail = run_game([], tail="")
        one = run_game([], tail="1")
        self.assertEqual(no_tail[0], one[0])

    def test_seeds_differ(self):
        a = run_game([], tail="1")
        b = run_game([], tail="2")
        self.assertNotEqual(a[0], b[0])

    def test_seed_from_tail(self):
        """The map for tail seed 7 matches the twin for seed 7 (not 1)."""
        text, pc, starved, tw, bus = self.run_and_twin([], seed=7)
        tw1 = Twin(1)
        self.assertNotEqual(tw.grid(), tw1.grid(), "seeds must differ")

    # ------------------------------------------------------------ Phase 1
    def test_movement_matches_twin(self):
        keys = ["h", "j", "j", "l", "l", "k", "n", "b", "u", "y"]
        text, pc, starved, tw, bus = self.run_and_twin(
            keys, max_steps=10_000_000)
        self.assert_frame_matches(text, tw, msg="movement")

    def test_uppercase_moves(self):
        keys = ["H", "L", "K", "J"]
        text, pc, starved, tw, bus = self.run_and_twin(
            keys, max_steps=10_000_000)
        self.assert_frame_matches(text, tw, msg="uppercase")

    def test_arrow_keys(self):
        keys = ["\x1b[D", "\x1b[C", "\x1b[A", "\x1b[B"]
        text, pc, starved, tw, bus = self.run_and_twin(
            keys, max_steps=10_000_000)
        self.assert_frame_matches(text, tw, msg="arrows")

    def test_blocked_by_wall(self):
        """Walk west to the room wall: the blocked key must not move the
        player (no turn consumed), and the game must match the twin."""
        tw = Twin(1)
        keys = []
        for _ in range(40):
            before = (tw.px, tw.py)
            moved = tw.apply("h")
            keys.append("h")
            if not moved:
                break
            self.assertNotEqual(before, (tw.px, tw.py), "walk west stalled")
        else:
            self.fail("never reached a west wall")
        # one more blocked press: twin must stay put
        before = tw.grid()
        tw.apply("h")
        self.assertEqual(before, tw.grid())
        keys.append("h")
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=1, max_steps=10_000_000)
        self.assert_frame_matches(text, tw2, msg="blocked")

    def test_gold_pickup(self):
        """Plan a straight path onto a gold pile and pick it up."""
        seed, plan, tw = self.plan_gold_walk()
        self.assertTrue(plan, "no gold walk found in seeds 1..12")
        text, pc, starved, tw2, bus = self.run_and_twin(plan, seed=seed)
        self.assertGreaterEqual(tw2.gold, 2, "gold must be picked up")
        self.assertEqual(tw2.gold, tw.gold)
        self.assertIn("you found", text)
        self.assert_frame_matches(text, tw2, msg="gold pickup")

    @staticmethod
    def plan_gold_walk():
        """Greedy walk (rook steps) from the player to the nearest pile."""
        for seed in range(1, 13):
            tw = Twin(seed)
            piles = tw.goldt
            if not piles:
                continue
            gx, gy, gv = min(piles, key=lambda p: (
                abs(p[0] - tw.px) + abs(p[1] - tw.py)))
            plan = []
            x, y = tw.px, tw.py
            ok = True
            while x != gx:
                d = "l" if gx > x else "h"
                nx = x + (1 if gx > x else -1)
                if tw.map[y][nx] in (0, 2):
                    ok = False
                    break
                plan.append(d)
                x = nx
            while ok and y != gy:
                d = "j" if gy > y else "k"
                ny = y + (1 if gy > y else -1)
                if tw.map[ny][x] in (0, 2):
                    ok = False
                    break
                plan.append(d)
                y = ny
            if not ok or len(plan) > 60:
                continue
            for k in plan:
                tw.apply(k)
            if tw.gold >= gv:
                return seed, plan, tw
        return None, None, None

    def test_rest_keys(self):
        for k in (".", "s", " "):
            text, pc, starved, tw, bus = self.run_and_twin([k])
            self.assert_frame_matches(text, tw, msg="rest %r" % k)

    def test_nostairs_message(self):
        text, pc, starved, tw, bus = self.run_and_twin([">"])
        self.assertIn("you see no stairs here", text)

    def test_unknown_key_ignored(self):
        text, pc, starved, tw, bus = self.run_and_twin(
            ["x", "\x01", "!"], max_steps=10_000_000)
        self.assertTrue(starved, "game must still be waiting for input")

    def test_quit(self):
        text, pc, starved, tw, bus = self.run_and_twin(["Q"])
        self.assertEqual(0, pc, "quit must warm boot")
        self.assertIn("Thanks for playing ROG80.", text)

    # ------------------------------------------------------------ Phase 2
    MNUM_ADDR = 0x0147
    MONST_ADDR = 0x014E

    def test_monsters_spawned(self):
        """The MONST cells must mirror the twin's spawn exactly."""
        for seed in (1, 3, 5, 7, 1234):
            text, pc, starved, tw, bus = self.run_and_twin([], seed=seed)
            m = bus.mem
            mnum = m[self.MNUM_ADDR]
            self.assertEqual(mnum, len(tw.mon), "seed %d count" % seed)
            for i, mon in enumerate(tw.mon):
                got = list(m[self.MONST_ADDR + 4 * i:
                             self.MONST_ADDR + 4 * i + 4])
                self.assertEqual(got, mon, "seed %d slot %d" % (seed, i))

    @staticmethod
    def plan_hunt(seed, max_keys=45):
        """BFS hunt: walk to the nearest living monster and bump-attack it
        until it is dead (or the key budget runs out). Twin-driven."""
        from collections import deque
        tw = Twin(seed)
        inv = {v: k for k, v in Twin.KEYS.items()}
        keys = []
        for _ in range(max_keys):
            if tw.dead:
                break
            mons = [(m[2], m[3]) for m in tw.mon if m[1] > 0]
            if not mons:
                break
            adj = set()
            for mx, my in mons:
                for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                          (1, 1), (1, -1), (-1, 1), (-1, -1)):
                    c = (mx + d[0], my + d[1])
                    if (0 <= c[0] < MW and 0 <= c[1] < MH
                            and tw.map[c[1]][c[0]] not in (0, 2)):
                        adj.add(c)
            start = (tw.px, tw.py)
            if start in adj:
                # bump the nearest monster
                mx, my = min(mons, key=lambda c: (
                    abs(c[0] - tw.px) + abs(c[1] - tw.py)))
                key = inv[(mx - tw.px, my - tw.py)]
            else:
                # BFS over passable cells to any cell adjacent to a monster
                prev = {start: None}
                q = deque([start])
                goal = None
                while q and goal is None:
                    cur = q.popleft()
                    for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                              (1, 1), (1, -1), (-1, 1), (-1, -1)):
                        c = (cur[0] + d[0], cur[1] + d[1])
                        if (c in prev or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                                or tw.map[c[1]][c[0]] in (0, 2)):
                            continue
                        prev[c] = cur
                        if c in adj:
                            goal = c
                            break
                        q.append(c)
                if goal is None:
                    return None, None, None
                path = []
                c = goal
                while prev[c] is not None:
                    path.append(c)
                    c = prev[c]
                nxt = path[-1]
                key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
            keys.append(key)
            tw.apply(key)
        return keys, tw, seed

    def test_combat_matches_twin(self):
        """Hunt a monster down: end state (grid, status, message) must match
        the twin, and the monster must actually have been fought."""
        best = None
        for seed in range(1, 26):
            keys, tw, sd = self.plan_hunt(seed)
            if keys is None:
                continue
            fought = any(m[1] == 0 for m in tw.mon) or tw.exp > 0 or tw.dead
            if fought and (best is None or len(keys) < len(best[0])):
                best = (keys, tw, sd)
            if best is not None and len(best[0]) <= 25:
                break
        self.assertIsNotNone(best, "no fight found in seeds 1..25")
        keys, tw, seed = best
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=25_000_000)
        self.assert_frame_matches(text, tw2, msg="combat seed %d" % seed)
        self.assertIn("you ", text)  # some combat message was printed

    @staticmethod
    def plan_death(seed_limit=400, turns=120):
        """Find the seed where resting gets the player killed fastest."""
        best = None
        for seed in range(1, seed_limit + 1):
            tw = Twin(seed)
            for n in range(1, turns + 1):
                tw.apply(".")
                if tw.dead:
                    if best is None or n < best[1]:
                        best = (seed, n)
                    break
        return best or (None, None)

    def test_death_screen(self):
        seed, n = self.plan_death()
        self.assertIsNotNone(seed, "no death found in seeds 1..60")
        keys = ["."] * n + ["x"]      # x: consumed by the death screen
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=25_000_000)
        self.assertEqual(0, pc, "death + key must warm boot")
        self.assertIn("you died", text)
        self.assertIn(" score: ", text)      # Phase 7 score line
        fr = frames(text)[-1]
        self.assertEqual(fr["msg"], tw2.msg)  # twin mirrors the score

    # ------------------------------------------------------------ Phase 3
    ITMT_ADDR = 0x016E
    INVT_ADDR = 0x0180
    WPN_ADDR = 0x0168
    ARMR_ADDR = 0x0169

    def test_items_spawned(self):
        """The ITMT cells must mirror the twin's item spawn exactly."""
        for seed in (1, 3, 5, 7, 1234):
            text, pc, starved, tw, bus = self.run_and_twin([], seed=seed)
            m = bus.mem
            for i, s in enumerate(tw.items):
                got = list(m[self.ITMT_ADDR + 3 * i:
                            self.ITMT_ADDR + 3 * i + 3])
                want = [s[0], s[1], s[2]] if s is not None else [0, 255, 0]
                self.assertEqual(got, want, "seed %d slot %d" % (seed, i))
            pack = list(m[self.INVT_ADDR:self.INVT_ADDR + 8])
            self.assertEqual(pack, [255] * 8, "seed %d pack" % seed)
            self.assertEqual(m[self.WPN_ADDR], 255, "seed %d wpn" % seed)
            self.assertEqual(m[self.ARMR_ADDR], 255, "seed %d armr" % seed)

    def test_item_glyphs_render(self):
        """Boot frames must contain only the expected item glyphs."""
        for seed in (1, 2, 3):
            text, pc, starved, tw, bus = self.run_and_twin([], seed=seed)
            self.assert_frame_matches(text, tw, msg="items seed %d" % seed)
            # frame equality already proves rendering; just require that
            # across the seeds at least one item glyph is visible
            g = "".join(grid_of(frames(text)[-1]))
            grid = tw.grid()
            for s in tw.items:
                if s is not None:
                    ch = GLYPH[ITAB[s[0]][0]]
                    if grid[s[2]][s[1]] == ch:
                        self.assertIn(ch, g)

    @staticmethod
    def plan_loot(seed, max_keys=60):
        """BFS walk to the nearest floor item and step onto it."""
        from collections import deque
        tw = Twin(seed)
        inv = {v: k for k, v in Twin.KEYS.items()}
        keys = []
        for _ in range(max_keys):
            if tw.dead:
                break
            items = [(s[1], s[2]) for s in tw.items if s is not None]
            if not items:
                break
            if (tw.px, tw.py) in items:
                break
            start = (tw.px, tw.py)
            blocked = {(m[2], m[3]) for m in tw.mon if m[1] > 0}
            prev = {start: None}
            q = deque([start])
            goal = None
            while q and goal is None:
                cur = q.popleft()
                for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                          (1, 1), (1, -1), (-1, 1), (-1, -1)):
                    c = (cur[0] + d[0], cur[1] + d[1])
                    if (c in prev or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                            or tw.map[c[1]][c[0]] in (0, 2)
                            or c in blocked):
                        continue
                    prev[c] = cur
                    if c in items:
                        goal = c
                        break
                    q.append(c)
            if goal is None:
                return None, None, None
            path = []
            c = goal
            while prev[c] is not None:
                path.append(c)
                c = prev[c]
            nxt = path[-1]
            key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
            keys.append(key)
            tw.apply(key)
        return keys, tw, seed

    def test_item_pickup(self):
        """Walk onto an item: pack, message and frame must match the twin."""
        best = None
        for seed in range(1, 26):
            keys, tw, sd = self.plan_loot(seed)
            if keys is None or tw.dead:
                continue
            if any(s is None for s in tw.items) and any(
                    t is not None for t in tw.pack):
                # an item was actually picked up
                if best is None or len(keys) < len(best[0]):
                    best = (keys, tw, sd)
            if best is not None and len(best[0]) <= 20:
                break
        self.assertIsNotNone(best, "no loot walk found in seeds 1..25")
        keys, tw, seed = best
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=25_000_000)
        self.assert_frame_matches(text, tw2, msg="loot seed %d" % seed)
        self.assertIn("you found a ", text)
        m = bus.mem
        pack = list(m[self.INVT_ADDR:self.INVT_ADDR + 8])
        want = [255 if t is None else t for t in tw2.pack]
        self.assertEqual(pack, want, "pack cells vs twin")

    @staticmethod
    def _sel(tw, kind):
        """The selection letter for the first pack slot of an ITAB kind
        (Phase 7: commands wait for a..h), or None if the pack has none."""
        for j, t in enumerate(tw.pack):
            if t is not None and ITAB[t][0] == kind:
                return chr(ord("a") + j)
        return None

    def test_item_commands(self):
        """After looting, w/W/q/i behave exactly as the twin predicts
        (Phase 7: each command consumes a selection letter)."""
        best = None
        for seed in range(1, 26):
            keys, tw, sd = self.plan_loot(seed)
            if keys is None or tw.dead:
                continue
            if any(t is not None and ITAB[t][0] == 1 for t in tw.pack):
                best = (keys, tw, sd)
                break
        self.assertIsNotNone(best, "no weapon loot found in seeds 1..25")
        keys, tw, seed = best
        script = list(keys)
        for cmd, kind in (("w", 1), ("W", 2), ("q", 3)):
            letter = self._sel(tw, kind)
            if letter is None:
                continue          # empty of that kind: message, no prompt
            script.append(cmd)
            script.append(letter)
        script += ["i", "x"]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="items seed %d" % seed)
        # the wield message can be overwritten by a monster action in
        # MTURN before the frame renders (the twin mirrors this), so the
        # WPN cell and frame match below are authoritative
        self.assertNotEqual(tw2.wpn, -1, "twin wielded the looted weapon")
        self.assertIn("inventory:", text)
        self.assertIn("a) ", text)
        m = bus.mem
        self.assertEqual(m[self.WPN_ADDR],
                         255 if tw2.wpn == -1 else tw2.wpn, "wielded weapon")

    def test_no_weapon_no_armour_no_potion(self):
        """Empty-pack commands: messages, and no turn consumed."""
        text, pc, starved, tw, bus = self.run_and_twin(
            ["w", "W", "q"], max_steps=10_000_000)
        self.assertIn("you have no weapon", text)
        self.assertIn("you have no armour", text)
        self.assertIn("you have no potion", text)
        self.assert_frame_matches(text, tw, msg="empty pack")

    def test_inventory_dismiss_consumes_key(self):
        """'i' then a move key: the move key must dismiss, not move."""
        tw = Twin(1)
        before = (tw.px, tw.py)
        keys = ["i", "h"]
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, max_steps=10_000_000)
        self.assertEqual((tw2.px, tw2.py), before, "dismiss must not move")
        self.assert_frame_matches(text, tw2, msg="inventory dismiss")

    @staticmethod
    def plan_stairs(seed, max_keys=80, depth=1, lvl=1):
        """BFS walk to the stairs cell and descend (from `depth`)."""
        from collections import deque
        tw = Twin(seed, depth)
        tw.lvl = lvl
        inv = {v: k for k, v in Twin.KEYS.items()}
        keys = []
        for _ in range(max_keys):
            if tw.dead:
                return None, None, None
            if tw.depth != depth:
                return None, None, None   # fell through a trap door
            if tw.map[tw.py][tw.px] == 5:
                keys.append(">")
                tw.apply(">")
                return keys, tw, seed
            start = (tw.px, tw.py)
            blocked = ({(m[2], m[3]) for m in tw.mon if m[1] > 0}
                       | {(tr[0], tr[1]) for tr in tw.traps
                          if tr[2] == 2})   # Phase 5: avoid trap doors
            prev = {start: None}
            q = deque([start])
            goal = None
            while q and goal is None:
                cur = q.popleft()
                for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                          (1, 1), (1, -1), (-1, 1), (-1, -1)):
                    c = (cur[0] + d[0], cur[1] + d[1])
                    if (c in prev or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                            or tw.map[c[1]][c[0]] in (0, 2)
                            or c in blocked):
                        continue
                    prev[c] = cur
                    if tw.map[c[1]][c[0]] == 5:
                        goal = c
                        break
                    q.append(c)
            if goal is None:
                return None, None, None
            path = []
            c = goal
            while prev[c] is not None:
                path.append(c)
                c = prev[c]
            nxt = path[-1]
            key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
            keys.append(key)
            tw.apply(key)
        return None, None, None

    def test_descend_matches_twin(self):
        """Walk to the stairs, '>': level 2 must match the twin exactly."""
        best = None
        for seed in range(1, 26):
            keys, tw, sd = self.plan_stairs(seed)
            if keys is None or tw.dead:
                continue
            if best is None or len(keys) < len(best[0]):
                best = (keys, tw, sd)
            if best is not None and len(best[0]) <= 15:
                break
        self.assertIsNotNone(best, "no stairs walk found in seeds 1..25")
        keys, tw, seed = best
        self.assertEqual(tw.depth, 2)
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=25_000_000)
        self.assertIn("welcome to level 2", text)
        self.assert_frame_matches(text, tw2, msg="descend seed %d" % seed)
        # depth cell + level-2 monster spawns must match the twin
        self.assertEqual(bus.mem[0x0105], tw2.depth, "DEPTH cell")
        m = bus.mem
        for i, mon in enumerate(tw2.mon):
            got = list(m[self.MONST_ADDR + 4 * i:
                        self.MONST_ADDR + 4 * i + 4])
            self.assertEqual(got, mon, "level-2 slot %d" % i)
        for i, s in enumerate(tw2.items):
            got = list(m[self.ITMT_ADDR + 3 * i:
                        self.ITMT_ADDR + 3 * i + 3])
            want = [s[0], s[1], s[2]] if s is not None else [0, 255, 0]
            self.assertEqual(got, want, "level-2 item slot %d" % i)

    def test_pack_survives_descent(self):
        """Loot an item, walk to the stairs, descend: pack persists."""
        plan = None
        for seed in range(1, 30):
            loot_keys, tw1, sd = self.plan_loot(seed)
            if loot_keys is None or tw1.dead:
                continue
            if not any(t is not None for t in tw1.pack):
                continue
            # continue the same twin to the stairs
            keys = list(loot_keys)
            tw = tw1
            from collections import deque
            inv = {v: k for k, v in Twin.KEYS.items()}
            ok = True
            for _ in range(80):
                if tw.dead:
                    ok = False
                    break
                if tw.map[tw.py][tw.px] == 5:
                    keys.append(">")
                    tw.apply(">")
                    break
                start = (tw.px, tw.py)
                blocked = {(mm[2], mm[3]) for mm in tw.mon if mm[1] > 0}
                prev = {start: None}
                q = deque([start])
                goal = None
                while q and goal is None:
                    cur = q.popleft()
                    for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                              (1, 1), (1, -1), (-1, 1), (-1, -1)):
                        c = (cur[0] + d[0], cur[1] + d[1])
                        if (c in prev
                                or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                                or tw.map[c[1]][c[0]] in (0, 2)
                                or c in blocked):
                            continue
                        prev[c] = cur
                        if tw.map[c[1]][c[0]] == 5:
                            goal = c
                            break
                        q.append(c)
                if goal is None:
                    ok = False
                    break
                path = []
                c = goal
                while prev[c] is not None:
                    path.append(c)
                    c = prev[c]
                nxt = path[-1]
                key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
                keys.append(key)
                tw.apply(key)
            if ok and tw.depth == 2 and any(t is not None for t in tw.pack):
                plan = (keys, tw, seed)
                break
        self.assertIsNotNone(plan, "no loot+stairs walk found in seeds 1..29")
        keys, tw, seed = plan
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=60_000_000)
        self.assertEqual(tw2.depth, 2)
        self.assert_frame_matches(text, tw2, msg="pack descent seed %d" % seed)
        pack = list(bus.mem[self.INVT_ADDR:self.INVT_ADDR + 8])
        want = [255 if t is None else t for t in tw2.pack]
        self.assertEqual(pack, want, "pack must survive the descent")

    # ------------------------------------------------------------ Phase 3b
    @property
    def _ring(self):
        return symbols()["ring"]

    def _sym(self, name):
        return symbols()[name]

    @staticmethod
    def plan_loot_kind(seed, kind, max_keys=60):
        """BFS walk to the nearest floor item of a given ITAB kind."""
        from collections import deque
        tw = Twin(seed)
        inv = {v: k for k, v in Twin.KEYS.items()}
        keys = []
        for _ in range(max_keys):
            if tw.dead:
                break
            items = [(s[1], s[2]) for s in tw.items
                     if s is not None and ITAB[s[0]][0] == kind]
            if not items:
                # nothing left of this kind on the floor: success iff we
                # picked one up (arrival removes the item in apply())
                if any(t is not None and ITAB[t][0] == kind
                       for t in tw.pack):
                    return keys, tw, seed
                return None, None, None
            if (tw.px, tw.py) in items:
                return keys, tw, seed
            start = (tw.px, tw.py)
            blocked = {(m[2], m[3]) for m in tw.mon if m[1] > 0}
            prev = {start: None}
            q = deque([start])
            goal = None
            while q and goal is None:
                cur = q.popleft()
                for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                          (1, 1), (1, -1), (-1, 1), (-1, -1)):
                    c = (cur[0] + d[0], cur[1] + d[1])
                    if (c in prev or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                            or tw.map[c[1]][c[0]] in (0, 2)
                            or c in blocked):
                        continue
                    prev[c] = cur
                    if c in items:
                        goal = c
                        break
                    q.append(c)
            if goal is None:
                return None, None, None
            path = []
            c = goal
            while prev[c] is not None:
                path.append(c)
                c = prev[c]
            nxt = path[-1]
            key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
            keys.append(key)
            tw.apply(key)
        return None, None, None

    def _loot_of_kind(self, kind, seeds=40):
        for seed in range(1, seeds + 1):
            keys, tw, sd = self.plan_loot_kind(seed, kind)
            if keys is None or tw.dead:
                continue
            if any(t is not None and ITAB[t][0] == kind for t in tw.pack):
                return keys, tw, sd
        return None, None, None

    def test_phase3b_empty(self):
        """Empty-pack r/z/p/e: messages, no turn, frame matches twin."""
        text, pc, starved, tw, bus = self.run_and_twin(
            ["r", "z", "p", "e"], max_steps=10_000_000)
        self.assertIn("you have no scroll", text)
        self.assertIn("you have no wand", text)
        self.assertIn("you have no ring", text)
        self.assertIn("you have no food", text)
        self.assert_frame_matches(text, tw, msg="phase3b empty pack")

    def test_scroll_read(self):
        """Loot a scroll and read it: teleport or sleep, frame + cells."""
        keys, tw, seed = self._loot_of_kind(4)
        self.assertIsNotNone(seed, "no scroll loot in seeds 1..40")
        script = keys + ["r", self._sel(tw, 4)]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="scroll seed %d" % seed)
        self.assertNotEqual((bus.mem[0x0106], bus.mem[0x0107]),
                            (0, 0), "player must exist")
        self.assertEqual(bus.mem[0x0106], tw2.px, "PX after teleport")
        self.assertEqual(bus.mem[0x0107], tw2.py, "PY after teleport")

    def test_wand_zap(self):
        """Loot a wand and zap: nearest monster, charges in WAUX."""
        keys, tw, seed = self._loot_of_kind(5)
        self.assertIsNotNone(seed, "no wand loot in seeds 1..40")
        script = keys + ["z", self._sel(tw, 5)]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="wand seed %d" % seed)
        # WAUX cells and the frame are authoritative; the hit message
        # can be overwritten by a monster action before the render
        waux = symbols()["waux"]
        got = list(bus.mem[waux:waux + 8])
        self.assertEqual(got, tw2.aux, "WAUX cells vs twin aux")

    def test_ring_puton(self):
        """Loot a ring and put it on: RING cell, frame, monsters."""
        keys, tw, seed = self._loot_of_kind(6)
        self.assertIsNotNone(seed, "no ring loot in seeds 1..40")
        script = keys + ["p", self._sel(tw, 6)]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="ring seed %d" % seed)
        # RING cell is authoritative; the message may be overwritten
        self.assertEqual(bus.mem[self._sym("ring")],
                         255 if tw2.ring == -1 else tw2.ring, "RING cell")

    def test_food_eat(self):
        """Loot a ration and eat it: HUNG cell must match the twin."""
        keys, tw, seed = self._loot_of_kind(7)
        self.assertIsNotNone(seed, "no food loot in seeds 1..40")
        script = keys + ["e", self._sel(tw, 7)]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="food seed %d" % seed)
        # note: the eat message can be overwritten by a monster action
        # before the frame renders (the twin mirrors this)
        self.assertEqual(bus.mem[self._sym("hung")], tw2.hung, "HUNG cell")

    def test_hunger_tick(self):
        """Ten rests: HUNG must tick down exactly like the twin."""
        seed = None
        for s in range(1, 41):
            tw = Twin(s)
            for _ in range(10):
                tw.apply(".")
            if not tw.dead:
                seed = s
                break
        self.assertIsNotNone(seed, "no survivable 10-rest seed in 1..40")
        text, pc, starved, tw2, bus = self.run_and_twin(
            ["."] * 10, seed=seed, max_steps=25_000_000)
        self.assert_frame_matches(text, tw2, msg="hunger seed %d" % seed)
        self.assertEqual(bus.mem[self._sym("hung")], tw2.hung, "HUNG tick")

    def test_famine(self):
        """HUNG poked to 1 (after boot): two rests starve 1 HP and
        faint; the HUNG cell and frame must match the twin."""
        hung = self._sym("hung")
        text, pc, starved, bus = run_game_poked(
            [".", "."], tail="1", patches={hung: 1}, max_steps=10_000_000)
        tw = Twin(1)
        tw.hung = 1
        tw.apply(".")
        tw.apply(".")
        self.assertFalse(tw.dead, "twin must survive 2 starvation ticks")
        self.assertEqual(tw.msg, "you faint from hunger")
        self.assertIn("you faint from hunger", text)
        self.assertEqual(bus.mem[hung], tw.hung, "HUNG after famine")
        self.assertEqual(tw.hp, 11)
        self.assert_frame_matches(text, tw, msg="famine")

    def test_levelup_after_kill(self):
        """EXPL poked to 9 (after boot): the first kill must level the
        player up (regression for the old MUL16-clobbered compare)."""
        expl = self._sym("expl")
        best = None
        for seed in range(1, 41):
            keys, tw, sd = self.plan_hunt(seed)
            if keys is None:
                continue
            tw2 = Twin(sd)
            tw2.exp = 9
            for k in keys:
                tw2.apply(k)
            if tw2.lvl == 2 and not tw2.dead:
                best = (keys, sd)
                break
        self.assertIsNotNone(best, "no level-up hunt in seeds 1..40")
        keys, seed = best
        text, pc, starved, bus = run_game_poked(
            keys, tail=str(seed),
            patches={expl: 9, expl + 1: 0}, max_steps=60_000_000)
        tw2 = Twin(seed)
        tw2.exp = 9
        for k in keys:
            tw2.apply(k)
        self.assertEqual(tw2.lvl, 2, "twin must reach level 2")
        self.assertIn("you feel stronger now", text)
        self.assertEqual(bus.mem[self._sym("lvl")], tw2.lvl, "LVL cell")
        self.assert_frame_matches(text, tw2, msg="levelup seed %d" % seed)

    @staticmethod
    def plan_trap(ttype, seeds=40, max_keys=60):
        """BFS walk onto the nearest trap of a type (the twin sees them).
        Returns (keys, twin, seed) or (None, None, None). A door springing
        mid-walk (even an incidental one) counts as success."""
        from collections import deque
        inv = {v: k for k, v in Twin.KEYS.items()}
        for seed in range(1, seeds + 1):
            tw = Twin(seed)
            depth0 = tw.depth
            keys = []
            ok = False
            for _ in range(max_keys):
                if tw.dead:
                    break
                if tw.depth != depth0 and ttype == 2:
                    ok = True          # fell through a trap door
                    break
                traps = [(tr[0], tr[1]) for tr in tw.traps
                         if tr[2] == ttype]
                if not traps:
                    break
                if (tw.px, tw.py) in traps:
                    ok = True          # stepped onto the trap
                    break
                start = (tw.px, tw.py)
                blocked = {(m[2], m[3]) for m in tw.mon if m[1] > 0}
                prev = {start: None}
                q = deque([start])
                goal = None
                while q and goal is None:
                    cur = q.popleft()
                    for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                              (1, 1), (1, -1), (-1, 1), (-1, -1)):
                        c = (cur[0] + d[0], cur[1] + d[1])
                        if (c in prev
                                or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                                or tw.map[c[1]][c[0]] in (0, 2)
                                or c in blocked):
                            continue
                        prev[c] = cur
                        if c in traps:
                            goal = c
                            break
                        q.append(c)
                if goal is None:
                    break
                path = []
                c = goal
                while prev[c] is not None:
                    path.append(c)
                    c = prev[c]
                nxt = path[-1]
                key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
                keys.append(key)
                tw.apply(key)
            if ok:
                return keys, tw, seed
        return None, None, None

    def test_trap_dart(self):
        """Walk onto a dart trap: damage, '^' discovered, TRAPT cells."""
        keys, tw, seed = self.plan_trap(1)
        self.assertIsNotNone(seed, "no dart walk in seeds 1..40")
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="dart seed %d" % seed)
        self.assertEqual(bus.mem[self._sym("hp")], tw2.hp, "HP after dart")
        trapt = self._sym("trapt")
        got = sorted(tuple(bus.mem[trapt + 4 * i:trapt + 4 * i + 4])
                     for i in range(8) if bus.mem[trapt + 4 * i] != 255)
        want = sorted(tuple(tr) for tr in tw2.traps)
        self.assertEqual(got, want, "TRAPT cells vs twin traps")
        self.assertTrue(any(tr[3] for tr in tw2.traps),
                        "the sprung trap must be discovered")

    def test_trap_door(self):
        """Walk onto a trap door: fall a level, DEPTH and frame match."""
        keys, tw, seed = self.plan_trap(2)
        self.assertIsNotNone(seed, "no trap-door walk in seeds 1..40")
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=60_000_000)
        self.assert_frame_matches(text, tw2, msg="door seed %d" % seed)
        self.assertEqual(tw2.depth, 2, "twin must be on level 2")
        self.assertEqual(bus.mem[0x0105], tw2.depth, "DEPTH after the fall")
        # no monster turn runs after the fall, so the message survives
        self.assertIn("you fell through a trap door", text)

    def test_regen(self):
        """HP poked to 1 (after boot): 8 rests regen to 3 (1/4 turns)."""
        seed = None
        for s in range(1, 41):
            tw = Twin(s)
            tw.hp = 1
            for _ in range(8):
                tw.apply(".")
            if tw.hp == 3 and not tw.dead:
                seed = s
                break
        self.assertIsNotNone(seed, "no clean 8-rest regen seed in 1..40")
        hp = self._sym("hp")
        text, pc, starved, bus = run_game_poked(
            ["."] * 8, tail=str(seed), patches={hp: 1},
            max_steps=25_000_000)
        tw2 = Twin(seed)
        tw2.hp = 1
        for _ in range(8):
            tw2.apply(".")
        self.assertEqual(tw2.hp, 3, "twin regen check")
        self.assertEqual(bus.mem[hp], tw2.hp, "HP after regen")
        self.assert_frame_matches(text, tw2, msg="regen seed %d" % seed)

    def test_hunger_warn(self):
        """HUNG poked to 101/51: the hungry/weak warnings print."""
        hung = self._sym("hung")
        for poke, want in ((101, "you are starting to feel hungry"),
                           (51, "you feel weak with hunger")):
            seed = None
            for s in range(1, 41):
                tw = Twin(s)
                tw.hung = poke
                tw.apply(".")
                if tw.msg == want and not tw.dead:
                    seed = s
                    break
            self.assertIsNotNone(seed, "no %r seed in 1..40" % want)
            text, pc, starved, bus = run_game_poked(
                ["."], tail=str(seed), patches={hung: poke},
                max_steps=10_000_000)
            tw = Twin(seed)
            tw.hung = poke
            tw.apply(".")
            self.assertEqual(tw.msg, want)
            self.assertIn(want, text)
            self.assertEqual(bus.mem[hung], poke - 1, "HUNG after tick")
            self.assert_frame_matches(text, tw, msg=want)

    def test_status_exp(self):
        """The status line carries E:exp (16-bit PR16B append)."""
        text, pc, starved, tw, bus = self.run_and_twin([], seed=1)
        frs = frames(text)
        self.assertTrue(frs, "no frames rendered")
        self.assertIn("L:1 E:0", frs[-1]["stat"])
        self.assert_frame_matches(text, tw, msg="boot status")

    def test_seed_cell_matches_twin(self):
        """After generation the PRNG state must equal the twin's seed."""
        text, pc, starved, tw, bus = self.run_and_twin([], seed=5)
        lo, hi = bus.mem[0x0103], bus.mem[0x0104]   # SEED cells
        self.assertEqual(tw.seed, lo | (hi << 8),
                         "PRNG consumption differs between game and twin")

    # ------------------------------------------------------ Phase 6: amulet

    @staticmethod
    def plan_amulet(seeds=40, max_keys=80, lvl=20):
        """On the depth-26 boot level, BFS walk to the amulet of Yendor
        (floor item type 19) and pick it up. The twin plans with LVL
        poked (monsters at depth 26 are deadly; the run pokes it too)."""
        from collections import deque
        inv = {v: k for k, v in Twin.KEYS.items()}
        for seed in range(1, seeds + 1):
            tw = Twin(seed, 26)
            tw.lvl = lvl
            keys = []
            ok = False
            for _ in range(max_keys):
                if tw.dead or tw.depth != 26:
                    break
                if 19 in [t for t in tw.pack if t is not None]:
                    ok = True
                    break
                cells = [(s[1], s[2]) for s in tw.items
                         if s is not None and s[0] == 19]
                if not cells:
                    break
                start = (tw.px, tw.py)
                blocked = ({(m[2], m[3]) for m in tw.mon if m[1] > 0}
                           | {(tr[0], tr[1]) for tr in tw.traps
                              if tr[2] == 2})
                prev = {start: None}
                q = deque([start])
                goal = None
                while q and goal is None:
                    cur = q.popleft()
                    for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                              (1, 1), (1, -1), (-1, 1), (-1, -1)):
                        c = (cur[0] + d[0], cur[1] + d[1])
                        if (c in prev
                                or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                                or tw.map[c[1]][c[0]] in (0, 2)
                                or c in blocked):
                            continue
                        prev[c] = cur
                        if c in cells:
                            goal = c
                            break
                        q.append(c)
                if goal is None:
                    break
                path = []
                c = goal
                while prev[c] is not None:
                    path.append(c)
                    c = prev[c]
                nxt = path[-1]
                key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
                keys.append(key)
                tw.apply(key)
            if ok:
                return keys, tw, seed
        return None, None, None

    @staticmethod
    def _stairs_step(tw, keys):
        """One BFS step toward the stairs; True when standing on them."""
        from collections import deque
        if tw.map[tw.py][tw.px] == 5:
            return True
        inv = {v: k for k, v in Twin.KEYS.items()}
        start = (tw.px, tw.py)
        blocked = ({(m[2], m[3]) for m in tw.mon if m[1] > 0}
                   | {(tr[0], tr[1]) for tr in tw.traps if tr[2] == 2})
        prev = {start: None}
        q = deque([start])
        goal = None
        while q and goal is None:
            cur = q.popleft()
            for d in ((1, 0), (-1, 0), (0, 1), (0, -1),
                      (1, 1), (1, -1), (-1, 1), (-1, -1)):
                c = (cur[0] + d[0], cur[1] + d[1])
                if (c in prev
                        or not (0 <= c[0] < MW and 0 <= c[1] < MH)
                        or tw.map[c[1]][c[0]] in (0, 2)
                        or c in blocked):
                    continue
                prev[c] = cur
                if tw.map[c[1]][c[0]] == 5:
                    goal = c
                    break
                q.append(c)
        if goal is None:
            return False
        path = []
        c = goal
        while prev[c] is not None:
            path.append(c)
            c = prev[c]
        nxt = path[-1]
        key = inv[(nxt[0] - tw.px, nxt[1] - tw.py)]
        keys.append(key)
        tw.apply(key)
        return tw.map[tw.py][tw.px] == 5

    @staticmethod
    def plan_ascend(seeds=25, max_keys=160):
        """Descend to level 2, then walk to the stairs and ascend with
        '<'. Returns (keys, twin, seed) ending on depth 1."""
        for seed in range(1, seeds + 1):
            tw = Twin(seed)
            keys = []
            ok = True
            for _ in range(max_keys):          # phase 1: to the stairs
                if tw.dead or tw.depth != 1:
                    ok = False
                    break
                if RogueBare._stairs_step(tw, keys):
                    break
            if not ok or tw.dead or tw.depth != 1:
                continue
            keys.append(">")
            tw.apply(">")
            if tw.dead or tw.depth != 2:
                continue
            for _ in range(max_keys):          # phase 2: back to the top
                if tw.dead or tw.depth != 2:
                    ok = False
                    break
                if RogueBare._stairs_step(tw, keys):
                    break
            if not ok or tw.dead or tw.depth != 2:
                continue
            keys.append("<")
            tw.apply("<")
            if tw.dead or tw.depth != 1:
                continue
            return keys, tw, seed
        return None, None, None

    @staticmethod
    def plan_stairs_stay(seeds=40, max_keys=80):
        """BFS walk to the stairs cell, but do NOT descend."""
        for seed in range(1, seeds + 1):
            tw = Twin(seed)
            keys = []
            for _ in range(max_keys):
                if tw.dead or tw.depth != 1:
                    break
                if RogueBare._stairs_step(tw, keys):
                    return keys, tw, seed
        return None, None, None

    def test_amulet_level(self):
        """DEPTH poked to 25 at boot: descend '>' -> level 26 carries
        the amulet instead of stairs; frame + ITMT match the twin."""
        depth = self._sym("depth")
        keys, tw, seed = self.plan_stairs(1, depth=25, lvl=20)
        self.assertIsNotNone(seed, "no stairs walk at depth 25")
        text, pc, starved, bus = run_game_poked(
            keys, tail=str(seed),
            patches={depth: 25, self._sym("lvl"): 20},
            max_steps=60_000_000)
        self.assertEqual(tw.depth, 26, "twin must be on level 26")
        self.assertIn("welcome to level 26", text)
        self.assertEqual(bus.mem[depth], 26, "DEPTH cell")
        self.assert_frame_matches(text, tw,
                                  msg="amulet level seed %d" % seed)
        # exactly one amulet on the floor, and no stairs anywhere
        amus = [s for s in tw.items if s is not None and s[0] == 19]
        self.assertEqual(len(amus), 1, "one amulet at depth 26")
        self.assertFalse(any(5 in row for row in tw.map),
                         "no stairs at depth 26")
        itmt = self._sym("itmt")
        got = sorted(tuple(bus.mem[itmt + 3 * i:itmt + 3 * i + 3])
                     for i in range(6) if bus.mem[itmt + 3 * i + 1] != 255)
        want = sorted(tuple(s) for s in tw.items if s is not None)
        self.assertEqual(got, want, "ITMT cells vs twin items")

    def test_amulet_pickup(self):
        """DEPTH poked to 26 at boot: the boot level IS the amulet
        level. '>' finds no stairs; the amulet walks and packs."""
        depth = self._sym("depth")
        keys, tw, seed = self.plan_amulet()
        self.assertIsNotNone(seed, "no amulet walk in seeds 1..40")
        script = [">"] + keys
        tw2 = Twin(seed, 26)
        tw2.lvl = 20
        for k in script:
            tw2.apply(k)
        text, pc, starved, bus = run_game_poked(
            script, tail=str(seed),
            patches={depth: 26, self._sym("lvl"): 20},
            max_steps=60_000_000)
        self.assertIn("you see no stairs here", text)
        self.assertEqual(tw2.depth, 26, "twin still on level 26")
        self.assertIn(19, [t for t in tw2.pack if t is not None],
                      "twin must carry the amulet")
        invt = self._sym("invt")
        got = [bus.mem[invt + i] for i in range(8)]
        want = [255 if t is None else t for t in tw2.pack]
        self.assertEqual(got, want, "INVT cells vs twin pack")
        self.assert_frame_matches(text, tw2,
                                  msg="amulet pickup seed %d" % seed)

    def test_win(self):
        """INVT[0] poked to 19 (the amulet): walk to the stairs at
        depth 1, '<' -> the win message, DFLG = 2, frame matches."""
        invt = self._sym("invt")
        keys, tw, seed = self.plan_stairs_stay()
        self.assertIsNotNone(seed, "no stairs walk (stay)")
        script = keys + ["<"]
        tw2 = Twin(seed)
        tw2.pack[0] = 19
        for k in script:
            tw2.apply(k)
        self.assertTrue(tw2.dead, "twin must win")
        self.assertEqual(tw2.msg,
                         "you escaped with the amulet of yendor"
                         " score: 0")
        text, pc, starved, bus = run_game_poked(
            script, tail=str(seed), patches={invt: 19},
            max_steps=60_000_000)
        self.assertIn("you escaped with the amulet of yendor", text)
        self.assertEqual(bus.mem[self._sym("dflg")], 2, "win flag")
        self.assertEqual(bus.mem[invt + 0], 19, "the poked amulet")
        self.assert_frame_matches(text, tw2, msg="win seed %d" % seed)

    def test_ascend_from_level2(self):
        """Descend to 2, then '<' on the stairs: back to level 1."""
        keys, tw, seed = self.plan_ascend()
        self.assertIsNotNone(seed, "no ascend walk in seeds 1..25")
        self.assertEqual(tw.depth, 1, "twin must be back on level 1")
        text, pc, starved, tw2, bus = self.run_and_twin(
            keys, seed=seed, max_steps=120_000_000)
        self.assertEqual(tw2.depth, 1, "twin must be on level 1")
        self.assertIn("welcome to level 1", text)
        self.assertEqual(bus.mem[self._sym("depth")], 1, "DEPTH cell")
        self.assert_frame_matches(text, tw2, msg="ascend seed %d" % seed)

    def test_ascend_top_without_amulet(self):
        """'<' on the stairs at depth 1 without the amulet: turned
        away, no level change, game continues."""
        keys, tw, seed = self.plan_stairs_stay()
        self.assertIsNotNone(seed, "no stairs walk (stay)")
        script = keys + ["<", "."]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assertIn("there is nothing up there", text)
        self.assertEqual(tw2.depth, 1, "still on level 1")
        self.assertFalse(tw2.dead)
        self.assertEqual(bus.mem[self._sym("depth")], 1, "DEPTH cell")
        self.assert_frame_matches(text, tw2, msg="top seed %d" % seed)

    def test_ascend_off_stairs(self):
        """'<' with no stairs underfoot: the no-stairs message."""
        text, pc, starved, tw, bus = self.run_and_twin(["<"], seed=1)
        self.assertEqual(tw.msg, "you see no stairs here")
        self.assertEqual(tw.depth, 1)
        self.assert_frame_matches(text, tw, msg="off-stairs")

    # ------------------------------------------------------ Phase 7: polish

    def test_select_letter(self):
        """'q' waits for a pack letter: an invalid key is ignored, the
        letter quaffs the selected potion."""
        keys, tw, seed = self._loot_of_kind(3)
        self.assertIsNotNone(seed, "no potion loot in seeds 1..40")
        letter = self._sel(tw, 3)
        script = keys + ["q", "x", letter]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assertFalse(any(t is not None and ITAB[t][0] == 3
                             for t in tw2.pack), "potion consumed")
        self.assert_frame_matches(text, tw2,
                                  msg="select seed %d" % seed)

    def test_select_esc(self):
        """ESC cancels a pending selection: 'never mind', nothing
        consumed, no turn."""
        keys, tw, seed = self._loot_of_kind(3)
        self.assertIsNotNone(seed, "no potion loot in seeds 1..40")
        script = keys + ["q", "\x1b", "x"]   # lone ESC: GETK pushes the
        # next char back, so a follow-up key must exist (it is ignored
        # after the cancellation)
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assertIn("never mind", text)
        self.assertTrue(any(t is not None and ITAB[t][0] == 3
                            for t in tw2.pack), "potion untouched")
        self.assertFalse(tw2.dead)
        self.assert_frame_matches(text, tw2,
                                  msg="esc seed %d" % seed)

    def test_drop(self):
        """'d' + letter drops the item onto the floor: INVT and ITMT
        cells match the twin."""
        best = None
        for seed in range(1, 41):
            keys, tw, sd = self.plan_loot(seed)
            if keys is None or tw.dead:
                continue
            if any(t is not None for t in tw.pack):
                best = (keys, tw, sd)
                break
        self.assertIsNotNone(best, "no loot walk in seeds 1..40")
        keys, tw, seed = best
        letter = next(chr(ord("a") + j) for j, t in enumerate(tw.pack)
                      if t is not None)
        script = keys + ["d", letter]
        text, pc, starved, tw2, bus = self.run_and_twin(
            script, seed=seed, max_steps=60_000_000)
        self.assertIn("you dropped the ", text)
        m = bus.mem
        got = [m[self.INVT_ADDR + i] for i in range(8)]
        want = [255 if t is None else t for t in tw2.pack]
        self.assertEqual(got, want, "INVT cells vs twin pack")
        itmt = self.ITMT_ADDR
        goti = sorted(tuple(m[itmt + 3 * i:itmt + 3 * i + 3])
                      for i in range(6) if m[itmt + 3 * i + 1] != 255)
        wanti = sorted(tuple(s) for s in tw2.items if s is not None)
        self.assertEqual(goti, wanti, "ITMT cells vs twin items")
        self.assert_frame_matches(text, tw2,
                                  msg="drop seed %d" % seed)

    def test_drop_empty(self):
        """'d' with an empty pack: the message, no turn, no prompt."""
        text, pc, starved, tw, bus = self.run_and_twin(
            ["d"], max_steps=10_000_000)
        self.assertIn("you have nothing to drop", text)
        self.assertFalse(tw.dead)
        self.assert_frame_matches(text, tw, msg="empty drop")


if __name__ == "__main__":
    unittest.main(verbosity=2)
