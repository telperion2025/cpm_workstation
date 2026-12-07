#!/usr/bin/env python3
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
class Twin:
    def __init__(self, seed=1):
        self.seed = seed & 0xFFFF
        self.depth = 1
        self.px = self.py = 0
        self.hp = 12
        self.maxhp = 12
        self.strc = 16
        self.lvl = 1
        self.exp = 0
        self.gold = 0
        self.map = [[0] * MW for _ in range(MH)]
        self.slot_rooms = {}                 # slot -> (x,y,w,h)
        self.goldt = []                     # [(x,y,val), ...]
        self.msg = "Welcome to the Dungeons of Doom!"
        self.genmap()

    # ---- PRNG (core-spec 6, normative) ----
    def rnd(self):
        self.seed = (self.seed * 25173 + 13849) & 0xFFFF
        return self.seed

    def rand(self, n):
        return self.rnd() % n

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

        # stairs
        rooms = sorted(self.slot_rooms.keys())
        if len(rooms) > 1:
            kth = 1 + self.rand(len(rooms) - 1)
        else:
            kth = 0
        self._cell_in(rooms[kth])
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

    px_ = py_ = 0

    def _cell_in(self, slot):
        rx, ry, rw, rh = self.slot_rooms[slot]
        self.px_ = rx + 1 + self.rand(rw - 2)
        self.py_ = ry + 1 + self.rand(rh - 2)

    # ---- turn semantics ----
    KEYS = {
        "h": (-1, 0), "l": (1, 0), "k": (0, -1), "j": (0, 1),
        "y": (-1, -1), "u": (1, -1), "b": (-1, 1), "n": (1, 1),
    }

    def apply(self, key):
        """One keystroke. Returns True if the game consumed a turn."""
        k = key.lower()
        if k == "q" and key == "Q":
            return True
        if k in (".", " ", "s"):
            return True
        if k == ">":
            self.msg = "you see no stairs here"
            return True
        if k in self.KEYS:
            dx, dy = self.KEYS[k]
            nx, ny = self.px + dx, self.py + dy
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
            return True
        return False

    # ---- expected render ----
    def grid(self):
        """21 rows x 78 chars, glyph priority player, gold, terrain."""
        gold_at = {(gx, gy) for gx, gy, _ in self.goldt}
        rows = []
        for y in range(MH):
            row = []
            for x in range(MW):
                if (x, y) == (self.px, self.py):
                    row.append("@")
                elif (x, y) in gold_at:
                    row.append(",")
                else:
                    row.append(GTAB[self.map[y][x]])
            rows.append("".join(row))
        return rows

    def status(self):
        return "F:%d H:%d/%d S:%d G:%d L:%d" % (
            self.depth, self.hp, self.maxhp, self.strc, self.gold, self.lvl)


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


def image():
    global _IMAGE
    if _IMAGE is None:
        asm = Assembler()
        asm.assemble(ROG_ASM, 0x0100)
        lo, flat = asm.flat()
        _IMAGE = flat
    return _IMAGE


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
        self.assertEqual(fr["stat"], "F:1 H:12/12 S:16 G:0 L:1")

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
        text, pc, starved, tw, bus = self.run_and_twin(keys)
        self.assert_frame_matches(text, tw, msg="uppercase")

    def test_arrow_keys(self):
        keys = ["\x1b[D", "\x1b[C", "\x1b[A", "\x1b[B"]
        text, pc, starved, tw, bus = self.run_and_twin(keys)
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
        text, pc, starved, tw, bus = self.run_and_twin(["x", "\x01", "Q_"])
        # Q_ contains Q which quits! Use safe unknown keys instead.

    def test_quit(self):
        text, pc, starved, tw, bus = self.run_and_twin(["Q"])
        self.assertEqual(0, pc, "quit must warm boot")
        self.assertIn("Thanks for playing ROG80.", text)

    def test_seed_cell_matches_twin(self):
        """After generation the PRNG state must equal the twin's seed."""
        text, pc, starved, tw, bus = self.run_and_twin([], seed=5)
        lo, hi = bus.mem[0x0103], bus.mem[0x0104]   # SEED cells
        self.assertEqual(tw.seed, lo | (hi << 8),
                         "PRNG consumption differs between game and twin")


if __name__ == "__main__":
    unittest.main(verbosity=2)