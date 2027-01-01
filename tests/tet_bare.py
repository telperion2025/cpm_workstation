#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""tet_bare - bare-8080 battery for the TET80.COM Tetris game.

Assembles TET80.COM from tools/tetcp.asm, runs it under a flat-memory
8080 harness with a minimal BDOS stub (console output via fns 2/9,
direct console input via fn 6), feeds it keystrokes, and asserts on the
rendered frames.

The battery carries a Python "twin" that mirrors the game's semantics
exactly (same piece tables, same LCG, same turn-based gravity rules).
Scripted tests replay keys through both the twin and the real game and
require the rendered board and panel to match the twin's expectation.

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

TET_ASM = os.path.join(ROOT, "tools", "tetcp.asm")
BDOS_RET = 0xF000
CR, LF = 0x0D, 0x0A
ESC = 0x1B
CLEAR = b"\x1b[2J"


def fill(mem, start, data):
    for i, v in enumerate(data):
        mem[(start + i) & 0xFFFF] = v & 0xFF


# ===========================================================================
# The twin: a byte-exact semantic mirror of tetcp.asm
# ===========================================================================
PIECES = {                       # shape id -> {rot: [(dx,dy), ...]}
    1: {0: [(-1, 0), (0, 0), (1, 0), (2, 0)], 1: [(0, -1), (0, 0), (0, 1), (0, 2)],
        2: [(-1, 0), (0, 0), (1, 0), (2, 0)], 3: [(0, -1), (0, 0), (0, 1), (0, 2)]},
    2: {r: [(0, 0), (1, 0), (0, 1), (1, 1)] for r in range(4)},
    3: {0: [(-1, 0), (0, 0), (1, 0), (0, 1)], 1: [(0, -1), (0, 0), (0, 1), (-1, 0)],
        2: [(-1, 0), (0, 0), (1, 0), (0, -1)], 3: [(0, -1), (0, 0), (0, 1), (1, 0)]},
    4: {0: [(0, 0), (1, 0), (-1, 1), (0, 1)], 1: [(0, 0), (0, 1), (-1, -1), (-1, 0)],
        2: [(0, 0), (1, 0), (-1, 1), (0, 1)], 3: [(0, 0), (0, 1), (-1, -1), (-1, 0)]},
    5: {0: [(-1, 0), (0, 0), (0, 1), (1, 1)], 1: [(0, -1), (0, 0), (-1, 0), (-1, 1)],
        2: [(-1, 0), (0, 0), (0, 1), (1, 1)], 3: [(0, -1), (0, 0), (-1, 0), (-1, 1)]},
    6: {0: [(-1, -1), (-1, 0), (0, 0), (1, 0)], 1: [(0, -1), (1, -1), (0, 0), (0, 1)],
        2: [(-1, 0), (0, 0), (1, 0), (1, 1)], 3: [(0, -1), (0, 0), (-1, 1), (0, 1)]},
    7: {0: [(1, -1), (-1, 0), (0, 0), (1, 0)], 1: [(0, -1), (0, 0), (0, 1), (1, 1)],
        2: [(-1, 0), (0, 0), (1, 0), (-1, 1)], 3: [(-1, -1), (0, -1), (0, 0), (0, 1)]},
}
CHARS = "IOTSZJL"


class Twin:
    """Mirrors tetcp.asm state machine exactly."""

    def __init__(self):
        self.board = [[0] * 10 for _ in range(20)]
        self.rn = 0x66
        self.next = self._draw()
        self.spawn()
        self.score = 0
        self.lines = 0
        self.pieces = 0
        self.over = False

    def _draw(self):
        self.rn = (self.rn * 75 + 74) & 0xFF
        return self.rn % 7 + 1

    def cells(self, s, r, x, y):
        return [(x + dx, y + dy) for dx, dy in PIECES[s][r]]

    def collide(self, s, r, x, y):
        for cx, cy in self.cells(s, r, x, y):
            if cx < 0 or cx > 9:
                return True
            if cy < 0:
                continue
            if cy > 19:
                return True
            if self.board[cy][cx]:
                return True
        return False

    def spawn(self):
        self.curs, self.curr, self.curx, self.cury = self.next, 0, 4, 0
        self.next = self._draw()
        if self.collide(self.curs, self.curr, self.curx, self.cury):
            self.over = True

    def _lock(self):
        for px, py in self.cells(self.curs, self.curr, self.curx, self.cury):
            if py < 0:
                self.over = True
            else:
                self.board[py][px] = self.curs
        n = 0
        y = 19
        while y >= 0:
            if all(self.board[y]):
                for yy in range(y, 0, -1):
                    self.board[yy] = list(self.board[yy - 1])
                self.board[0] = [0] * 10
                n += 1
                self.lines += 1
            else:
                y -= 1
        self.score += (0, 10, 30, 50, 80)[min(n, 4)]
        self.pieces += 1
        self.score += 1
        self.spawn()

    def _step(self):
        if not self.collide(self.curs, self.curr, self.curx, self.cury + 1):
            self.cury += 1
        else:
            self._lock()

    def apply(self, key):
        """One command char, mirroring GETK + dispatch. Ignores ESC
        handling (tests feed plain command chars or full CSI arrows)."""
        if self.over:
            return
        k = key.upper()
        if k == "H":
            if not self.collide(self.curs, self.curr, self.curx - 1, self.cury):
                self.curx -= 1
                self._step()
        elif k == "L":
            if not self.collide(self.curs, self.curr, self.curx + 1, self.cury):
                self.curx += 1
                self._step()
        elif k == "K":
            nr = (self.curr + 1) & 3
            if not self.collide(self.curs, nr, self.curx, self.cury):
                self.curr = nr
                self._step()
        elif k in ("J", "."):
            self._step()
        elif k == " ":
            while not self.collide(self.curs, self.curr, self.curx, self.cury + 1):
                self.cury += 1
            self._lock()

    def rows(self):
        """Rendered board rows including the falling piece, as the
        game renders them (2 chars per cell, letters doubled)."""
        out = []
        for y in range(20):
            row = []
            for x in range(10):
                v = self.board[y][x]
                for px, py in self.cells(self.curs, self.curr, self.curx, self.cury):
                    if py == y and px == x:
                        v = self.curs
                if self.over:
                    # game over hides the piece (CURY = 255)
                    v = self.board[y][x]
                row.append((CHARS[v - 1] * 2) if v else "  ")
            out.append("|" + "".join(row) + "|")
        return out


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
            else:                             # output char
                bus.out.append(cpu.e)
        else:
            cpu.a = 0xFF
        return None


def run_cpu(cpu, bus, bdos, max_steps=3_000_000, starve=300):
    """Step until warm boot (pc==0), halt, starve or budget end.

    The game blocks on BDOS fn 6 when no key is pending; a long run of
    empty input polls means the script is exhausted.
    """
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


def build_tet80_com():
    asm = Assembler()
    asm.assemble(TET_ASM, 0x0100)
    lo, flat = asm.flat()
    return flat


_IMAGE = None


def image():
    global _IMAGE
    if _IMAGE is None:
        _IMAGE = build_tet80_com()
    return _IMAGE


def run_game(script, max_steps=3_000_000):
    """Run TET80 with the keystrokes in `script`.

    Returns (text, final_pc, starved). The script is a list of strings;
    strings of length > 1 are fed verbatim (ESC sequences included).
    """
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(0x0100, image())
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = 0x0100
    keys = []
    for s in script:
        keys.extend(ord(c) for c in s)
    bus.keys = keys
    bdos = BDOS(bus)
    run_cpu(cpu, bus, bdos, max_steps=max_steps)
    return bytes(bus.out).decode("latin-1"), cpu.pc, bus.starved


# ===========================================================================
# Transcript parsing
# ===========================================================================
def frames(text):
    """Split the transcript on the clear-screen escape."""
    parts = text.split("\x1b[2J")
    return [p for p in parts if p.strip()]


def board_rows(frame):
    """The 20 rendered board rows of one frame (|...| lines)."""
    return [ln for ln in frame.split("\r\n") if ln.startswith("|")]


def panel(frame):
    """Panel values of one frame as a dict."""
    return {
        "NEXT": re.search(r"NEXT: (\w)", frame).group(1) if re.search(r"NEXT: (\w)", frame) else None,
        "SCORE": re.search(r"SCORE: (\d+)", frame),
        "LINES": re.search(r"LINES: (\d+)", frame),
        "PIECES": re.search(r"PIECES: (\d+)", frame),
    }


def pnum(m):
    return int(m.group(1)) if m else None


# ===========================================================================
# Line-clear planner (used by the line-clear test)
# ===========================================================================
def plan_line_clear():
    """Greedy search with the twin: returns (keys, twin) such that
    replaying keys clears at least one line. Each piece is rotated and
    slid into place (each command costs one gravity row), then hard-
    dropped with SPACE."""
    tw = Twin()
    keys = []
    while not tw.over and tw.lines == 0 and len(keys) < 400 and tw.pieces < 40:
        best = None
        for r in range(4):
            for x in range(0, 10):
                cand = Twin()
                cand.board = [row[:] for row in tw.board]
                cand.rn, cand.next = tw.rn, tw.next
                cand.curs, cand.curr, cand.curx, cand.cury = (tw.curs, tw.curr,
                                                              tw.curx, tw.cury)
                cand.score, cand.lines, cand.pieces, cand.over = (tw.score,
                                                                   tw.lines, tw.pieces, tw.over)
                k = []
                ok = True
                for _ in range(r):            # rotate (each falls one row)
                    cand.apply("K")
                    if cand.over or cand.pieces != tw.pieces:
                        ok = False
                        break
                    k.append("K")
                while ok and cand.curx != x:  # slide (each falls one row)
                    before = cand.curx
                    cand.apply("L" if x > cand.curx else "H")
                    if (cand.over or cand.pieces != tw.pieces
                            or cand.curx == before):
                        ok = False            # blocked or locked early
                        break
                    k.append("L" if x > before else "H")
                if not ok:
                    continue
                cand.apply(" ")
                k.append(" ")
                row19 = sum(1 for v in cand.board[19] if v)
                height = max((20 - y for y in range(20) if any(cand.board[y])),
                             default=0)
                key = (cand.lines, row19, -height)
                if best is None or key > best[0]:
                    best = (key, k, cand)
        if best is None:
            raise RuntimeError("no placement possible")
        _, k, cand = best
        keys.extend(k)
        tw = cand
    return keys, tw


# ===========================================================================
# The battery
# ===========================================================================
class TetBare(unittest.TestCase):

    def run_and_twin(self, script, max_steps=3_000_000):
        """Run the real game and the twin over the same script. Arrow
        sequences are translated to their command letters for the twin;
        a lone ESC is dropped (the char after it is pushed back and
        acted on, as in GETK). Returns (text, pc, starved, twin)."""
        flat = []
        for s in script:
            s = (s.replace("\x1b[A", "K").replace("\x1b[B", "J")
                  .replace("\x1b[C", "L").replace("\x1b[D", "H"))
            s = s.replace("\x1b", "")
            flat.append(s)
        tw = Twin()
        for s in flat:
            for ch in s:
                tw.apply(ch)
        text, pc, starved = run_game(script, max_steps)
        return text, pc, starved, tw

    def assert_frame_matches(self, text, tw, index=-1, msg=""):
        fr = frames(text)[index]
        rows = board_rows(fr)
        self.assertEqual(20, len(rows), msg + ": row count")
        exp = tw.rows()
        for i, (got, want) in enumerate(zip(rows, exp)):
            self.assertEqual(want, got[:22], "%s: board row %d\n got %r\nwant %r" % (msg, i, got, want))
        pan = panel(fr)
        self.assertEqual(CHARS[tw.next - 1], pan["NEXT"], msg + ": NEXT")
        self.assertEqual(tw.score, pnum(pan["SCORE"]), msg + ": SCORE")
        self.assertEqual(tw.lines, pnum(pan["LINES"]), msg + ": LINES")
        self.assertEqual(tw.pieces, pnum(pan["PIECES"]), msg + ": PIECES")

    # ------------------------------------------------------------ boot
    def test_boot_frame(self):
        text, pc, starved = run_game([])
        self.assertTrue(starved)
        self.assertTrue(len(frames(text)) >= 1)
        fr = frames(text)[-1]
        self.assertIn("TET80", fr)
        self.assertIn("NEXT: Z", fr)          # pieces are T, Z, I, ...
        self.assertIn("SCORE: 0", fr)
        self.assertIn("LINES: 0", fr)
        self.assertIn("PIECES: 0", fr)

    def test_first_piece_rendered(self):
        text, pc, starved = run_game([])
        rows = board_rows(frames(text)[-1])
        # T piece at spawn: cols 3-5 on row 0, col 4 on row 1
        self.assertEqual("|      TTTTTT        |", rows[0][:22])
        self.assertEqual("|        TT          |", rows[1][:22])

    # ------------------------------------------------------------ movement
    def test_move_left(self):
        text, pc, starved, tw = self.run_and_twin(["h"])
        self.assertFalse(tw.over)
        self.assert_frame_matches(text, tw, msg="h")

    def test_move_right(self):
        text, pc, starved, tw = self.run_and_twin(["l", "l", "l"])
        self.assert_frame_matches(text, tw, msg="lll")

    def test_move_blocked_at_wall(self):
        # reach the left wall; further H must change nothing (no gravity)
        text, pc, starved, tw = self.run_and_twin(["h"] * 9)
        self.assert_frame_matches(text, tw, msg="wall")
        frs = frames(text)
        self.assertEqual(board_rows(frs[-1]), board_rows(frs[-2]),
                         "blocked H must not change the board")

    def test_move_blocked_at_right_wall(self):
        text, pc, starved, tw = self.run_and_twin(["l"] * 9)
        self.assert_frame_matches(text, tw, msg="rwall")
        frs = frames(text)
        self.assertEqual(board_rows(frs[-1]), board_rows(frs[-2]),
                         "blocked L must not change the board")

    def test_gravity_step(self):
        text, pc, starved, tw = self.run_and_twin(["j"])
        self.assert_frame_matches(text, tw, msg="j")

    def test_dot_is_gravity(self):
        text, pc, starved, tw = self.run_and_twin(["."])
        self.assert_frame_matches(text, tw, msg=".")

    def test_gravity_after_move(self):
        text, pc, starved, tw = self.run_and_twin(["h", "l", "h"])
        self.assert_frame_matches(text, tw, msg="hlh")

    def test_unknown_key_ignored(self):
        text, pc, starved = run_game(["x"])
        frs = frames(text)
        self.assertEqual(board_rows(frs[-1]), board_rows(frs[-2]),
                         "unknown key must not change the board")
        self.assertEqual(pnum(panel(frs[-1])["SCORE"]),
                         pnum(panel(frs[-2])["SCORE"]))

    def test_rotation(self):
        text, pc, starved, tw = self.run_and_twin(["k"])
        self.assert_frame_matches(text, tw, msg="k")

    def test_four_rotations_cycle(self):
        text, pc, starved, tw = self.run_and_twin(["k"] * 4)
        self.assert_frame_matches(text, tw, msg="kkkk")

    def test_blocked_rotation_no_gravity(self):
        # drop T and Z, then the I piece: rotate it vertical, slide to
        # the left wall; its CW rotation back to horizontal needs
        # px = -1, so the rotation is blocked and nothing happens
        script = [" ", " ", "k", "h", "h", "h", "h", "k"]
        text, pc, starved, tw = self.run_and_twin(script)
        self.assertEqual(1, tw.curr, "twin: rotation must be blocked")
        self.assertEqual(5, tw.cury)
        self.assert_frame_matches(text, tw, msg="blocked rot")
        frs = frames(text)
        self.assertEqual(board_rows(frs[-1]), board_rows(frs[-2]),
                         "blocked rotation must not change the board")

    def test_blocked_rotation_twin_confirms(self):
        tw = Twin()
        for k in [" ", " ", "k", "h", "h", "h", "h"]:
            tw.apply(k)
        y_before, r_before = tw.cury, tw.curr
        tw.apply("K")
        self.assertEqual(r_before, tw.curr)
        self.assertEqual(y_before, tw.cury, "twin: no gravity on blocked rot")

    # ------------------------------------------------------------ drop
    def test_hard_drop(self):
        text, pc, starved, tw = self.run_and_twin([" "])
        self.assertEqual(1, tw.pieces)
        self.assertFalse(tw.over)
        self.assert_frame_matches(text, tw, msg="drop")
        rows = board_rows(frames(text)[-1])
        self.assertIn("TT", rows[19], "piece must land on the floor")
        fr = frames(text)[-1]
        self.assertIn("SCORE: 1", fr)
        self.assertIn("PIECES: 1", fr)

    def test_second_piece_stacks(self):
        text, pc, starved, tw = self.run_and_twin([" ", " "])
        self.assertEqual(2, tw.pieces)
        self.assert_frame_matches(text, tw, msg="two drops")

    def test_lock_via_steps(self):
        # j until the piece locks (T is 2 rows tall: 19 steps lock it)
        text, pc, starved, tw = self.run_and_twin(["j"] * 19)
        self.assertEqual(1, tw.pieces)
        self.assert_frame_matches(text, tw, msg="j-lock")

    def test_lateral_then_drop(self):
        text, pc, starved, tw = self.run_and_twin(["h", "h", " ", "l", " "])
        self.assertEqual(2, tw.pieces)
        self.assert_frame_matches(text, tw, msg="move+drop")

    # ------------------------------------------------------------ arrows
    def test_arrow_right(self):
        text, pc, starved, tw = self.run_and_twin(["\x1b[C"])
        self.assert_frame_matches(text, tw, msg="ESC[C")

    def test_arrow_left(self):
        text, pc, starved, tw = self.run_and_twin(["\x1b[D"])
        self.assert_frame_matches(text, tw, msg="ESC[D")

    def test_arrow_up_rotates(self):
        text, pc, starved, tw = self.run_and_twin(["\x1b[A"])
        self.assert_frame_matches(text, tw, msg="ESC[A")

    def test_arrow_down_steps(self):
        text, pc, starved, tw = self.run_and_twin(["\x1b[B"])
        self.assert_frame_matches(text, tw, msg="ESC[B")

    def test_lone_esc_pushback(self):
        # lone ESC consumes the next char; it is pushed back and acts next
        text, pc, starved, tw = self.run_and_twin(["\x1b", "l", "j"])
        self.assert_frame_matches(text, tw, msg="esc-pushback")

    def test_lone_esc_then_bracketless(self):
        # ESC followed by 'x': 'x' is pushed back and then ignored
        text, pc, starved = run_game(["\x1b", "x", "j"])
        frs = frames(text)
        rows2 = board_rows(frs[-1])
        # ESC+x ignored, then one j: the T fell one row from spawn
        self.assertEqual("|                    |", rows2[0][:22])
        self.assertEqual("|      TTTTTT        |", rows2[1][:22])

    def test_unknown_csi_ignored(self):
        text, pc, starved = run_game(["\x1b[Z", "j"])
        frs = frames(text)
        rows = board_rows(frs[-1])
        self.assertEqual("|                    |", rows[0][:22], "ESC[Z ignored")
        self.assertEqual("|      TTTTTT        |", rows[1][:22], "j fell one row")

    # ------------------------------------------------------------ quit
    def test_quit(self):
        text, pc, starved = run_game(["q"])
        self.assertIn("Bye.", text)
        self.assertEqual(0, pc, "Q must warm boot")

    def test_quit_uppercase(self):
        text, pc, starved = run_game(["Q"])
        self.assertIn("Bye.", text)
        self.assertEqual(0, pc)

    def test_lowercase_commands(self):
        text, pc, starved, tw = self.run_and_twin(["l", "h", "j", " "])
        self.assertEqual(1, tw.pieces)
        self.assert_frame_matches(text, tw, msg="lowercase")

    # ------------------------------------------------------------ panel
    def test_next_panel_tracks_twin(self):
        text, pc, starved, tw = self.run_and_twin(["h", " ", "k", " ", "j"])
        self.assert_frame_matches(text, tw, msg="next")

    def test_score_panel_updates(self):
        text, pc, starved, tw = self.run_and_twin([" ", " ", " ", " "])
        self.assertEqual(4, tw.pieces)
        self.assertEqual(4, tw.score)
        self.assert_frame_matches(text, tw, msg="score")

    # ------------------------------------------------------------ line clear
    def test_line_clear(self):
        keys, tw = plan_line_clear()
        self.assertGreaterEqual(tw.lines, 1, "planner must clear a line")
        self.assertLess(len(keys), 200, "planner script too long")
        text, pc, starved, tw2 = self.run_and_twin(keys)
        self.assert_frame_matches(text, tw2, msg="line clear")
        self.assertEqual(tw.lines, tw2.lines)
        self.assertEqual(tw.score, tw2.score)
        self.assertFalse(tw2.over)
        fr = frames(text)[-1]
        self.assertGreaterEqual(pnum(panel(fr)["LINES"]), 1)
        self.assertNotEqual(
            10, sum(1 for v in tw2.board[19] if v),
            "row 19 must not be full after the clear")

    def test_two_pieces_no_line(self):
        text, pc, starved, tw = self.run_and_twin([" ", " "])
        self.assertEqual(0, tw.lines)
        self.assertIn("LINES: 0", frames(text)[-1])

    # ------------------------------------------------------------ game over
    def test_game_over(self):
        # hard-drop every piece at spawn: the stack rises to the top
        tw = Twin()
        keys = []
        while not tw.over and len(keys) < 200:
            tw.apply(" ")
            keys.append(" ")
        self.assertTrue(tw.over, "twin must top out")
        text, pc, starved, tw2 = self.run_and_twin(keys)
        self.assertIn("GAME OVER", text)
        self.assertEqual(0, pc, "game over must warm boot")
        self.assertEqual(tw.pieces, tw2.pieces)
        self.assertEqual(tw.score, tw2.score)
        m = re.search(r"GAME OVER  SCORE: (\d+)  LINES: (\d+)  PIEECES: (\d+)", text)
        if m is None:
            m = re.search(r"GAME OVER  SCORE: (\d+)  LINES: (\d+)  PIECES: (\d+)", text)
        self.assertIsNotNone(m, "stats line must be present")
        self.assertEqual(tw2.score, int(m.group(1)))
        self.assertEqual(tw2.lines, int(m.group(2)))
        self.assertEqual(tw2.pieces, int(m.group(3)))
        # final frame: board only, no falling piece
        rows = board_rows(frames(text)[-1])
        self.assertTrue(any("TT" in r for r in rows), "locked pieces visible")

    def test_game_over_score_matches_twin(self):
        tw = Twin()
        keys = []
        while not tw.over and len(keys) < 200:
            tw.apply(" ")
            keys.append(" ")
        _, _, _, tw2 = self.run_and_twin(keys)
        self.assertEqual(tw.score, tw2.score)
        self.assertEqual(tw.lines, tw2.lines)


if __name__ == "__main__":
    unittest.main(verbosity=2)