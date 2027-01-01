#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""vi_bare - bare-8080 battery for the VI80.COM CP/M editor.

Assembles VI80.COM from tools/vicp.asm, runs it under a flat-memory
8080 harness with a minimal BDOS stub (direct console I/O via fn 6/2/9,
disk via fns 15/16/20/21/22/26), feeds the console byte stream through
cpmw.console.Console, and asserts on the rendered 25x80 screen.

VI80 is vi-flavoured: modal (COMMAND/INSERT), rows 1..23 are the text
window with '~' markers past the buffer end, row 24 is the message /
':' / '/' line, row 25 is the status line (file, [Modified], line/col,
mode).

IMPORTANT (sandbox gotcha): never assign memory with bytearray slice
assignment (`mem[a:b] = data`) — this sandbox's Python corrupts
unrelated memory on slice assignment. Always use fill()/poke().
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

from cpmw.i8080 import I8080                      # noqa: E402
from cpmw.console import Console                  # noqa: E402
from tools.asm80 import Assembler                  # noqa: E402

VI_ASM = os.path.join(ROOT, "tools", "vicp.asm")
BDOS_RET = 0xF000
DMA_DEFAULT = 0x0080
FCB_BASE = 0x005C
CR, LF = 0x0D, 0x0A


def fill(mem, start, data):
    for i, v in enumerate(data):
        mem[(start + i) & 0xFFFF] = v & 0xFF


class FlatBus:
    def __init__(self):
        self.mem = bytearray(0x10000)
        self.out = bytearray()
        self.keys = []
        self.files = {}       # fcb addr -> {"data": bytearray, "pos": int, "name": str}
        self._dma = DMA_DEFAULT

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

    def fcb_name(self, fcb):
        raw = bytes(self.mem[(fcb + i) & 0xFFFF] & 0x7F for i in range(1, 12))
        name = raw[0:8].decode("latin-1").rstrip()
        ext = raw[8:11].decode("latin-1").rstrip()
        return name + ("." + ext if ext else "")


class BDOS:
    """Minimal BDOS dispatcher, driven from the pc==0xF000 intercept."""

    def __init__(self, bus):
        self.bus = bus
        self.sources = {}    # lowercase name -> file bytes (pre-seeded)

    def call(self, cpu):
        fn = cpu.c
        bus = self.bus
        if fn == 2:                     # console output
            bus.out.append(cpu.e)
        elif fn == 6:                   # direct console I/O: input poll
            cpu.a = bus.keys.pop(0) if bus.keys else 0
        elif fn == 9:                   # print string until '$'
            p = cpu.de
            while True:
                c = bus.mem[p & 0xFFFF]
                if c == 0x24:
                    break
                bus.out.append(c)
                p += 1
        elif fn == 15:                  # open file
            fcb = cpu.de
            name = bus.fcb_name(fcb).lower()
            if name in self.sources:
                bus.files[fcb] = {"data": bytearray(self.sources[name]),
                                  "pos": 0, "name": name}
                cpu.a = 0
            else:
                cpu.a = 0xFF
        elif fn == 16:                  # close file
            cpu.a = 0
        elif fn == 20:                  # read sequential
            f = bus.files.get(cpu.de)
            if f is None or f["pos"] >= len(f["data"]):
                bus.poke(bus._dma, bytes(128))
                cpu.a = 1
            else:
                chunk = f["data"][f["pos"]:f["pos"] + 128]
                bus.poke(bus._dma, bytes(chunk) + bytes(128 - len(chunk)))
                f["pos"] += 128
                cpu.a = 0
        elif fn == 21:                  # write sequential
            f = bus.files.get(cpu.de)
            if f is None:
                f = {"data": bytearray(), "pos": 0,
                     "name": bus.fcb_name(cpu.de).lower()}
                bus.files[cpu.de] = f
            f["data"] += bytes(bus.mem[bus._dma:bus._dma + 128])
            cpu.a = 0
        elif fn == 22:                  # make file
            bus.files[cpu.de] = {"data": bytearray(), "pos": 0,
                                 "name": bus.fcb_name(cpu.de).lower()}
            cpu.a = 0
        elif fn == 26:                  # set DMA
            bus._dma = cpu.de
        else:
            cpu.a = 0xFF
        return None


def run_cpu(cpu, bus, bdos, max_steps=15_000_000, starve=3000):
    """Step until warm boot (pc==0), halt, or the budget ends.

    The editor legitimately polls fn 6 forever when no key is pending,
    so a long run of empty polls is treated as 'input starved' and
    stops cleanly. A starved stop is recorded on the bus as
    bus.starved.
    """
    cpu.halted = False
    steps = 0
    empty_polls = 0
    bus.starved = False
    while True:
        if cpu.pc == BDOS_RET:
            fn = cpu.c
            had_keys = bool(bus.keys)
            bdos.call(cpu)
            cpu.step()
            steps += 1
            if fn == 6 and not had_keys:
                empty_polls += 1
                if empty_polls > starve:
                    bus.starved = True
                    break
            else:
                empty_polls = 0
            continue
        if cpu.halted or cpu.pc == 0:
            break
        cpu.step()
        steps += 1
        if steps > max_steps:
            raise RuntimeError("runaway execution at pc=0x%04X" % cpu.pc)
    return steps


def make_harness(image, at=0x0100):
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(at, image)
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = at
    return bus, cpu


def build_vi80_com():
    asm = Assembler()
    asm.assemble(VI_ASM, 0x0100)
    lo, flat = asm.flat()
    return flat


def fcb_bytes(name):
    """Build the 12-byte FCB header for 'NAME.EXT' (or all blanks)."""
    b = bytearray(12)
    b[0] = 0
    for i in range(1, 12):
        b[i] = 0x20          # CP/M pads FCB name fields with blanks
    if name:
        n, _, ext = name.partition(".")
        n, ext = n.upper()[:8], ext.upper()[:3]
        for i, ch in enumerate(n):
            b[1 + i] = ord(ch)
        for i, ch in enumerate(ext):
            b[9 + i] = ord(ch)
    return bytes(b)


def run_editor(image, keys=b"", filename=None, sources=None):
    """Run VI80.COM; return (console, bus)."""
    bus, cpu = make_harness(image)
    bus.poke(FCB_BASE, fcb_bytes(filename))
    bus.keys = list(keys)
    bdos = BDOS(bus)
    bdos.sources = sources or {}
    run_cpu(cpu, bus, bdos)
    con = Console()
    for ch in bus.out:
        con.conout(ch)
    return con, bus


def row(con, r):
    """Rendered row r (0-based), right-trimmed."""
    return "".join(con.screen[r]).rstrip()


def file_bytes(bus, name):
    for f in bus.files.values():
        if f["name"] == name.lower() and f["data"]:
            return bytes(f["data"])
    return None


def file_text(bus, name):
    data = file_bytes(bus, name)
    if data is None:
        return None
    return data.rstrip(b"\x00").rstrip(b"\x1a").decode("latin-1")


ESC = b"\x1b"
G = 0x07           # ^G
BS = b"\x08"


class Vi80Battery(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.image = build_vi80_com()

    def _run(self, keys, filename=None, sources=None):
        return run_editor(self.image, keys, filename, sources)

    # ------------------------------------------------------------- basics

    def test_new_file(self):
        con, bus = self._run(b"")
        self.assertIn("[ New File ]", row(con, 23))
        self.assertEqual(row(con, 0), "~")
        self.assertIn("VI80", row(con, 24))
        self.assertIn("No File", row(con, 24))
        self.assertIn("COMMAND", row(con, 24))

    def test_load_message(self):
        src = b"one\r\ntwo\r\n\x1a"
        con, bus = self._run(b"", filename="S.TXT", sources={"s.txt": src})
        self.assertIn("Read 2 lines, 6 characters", row(con, 23))
        self.assertEqual(row(con, 0), "one")
        self.assertEqual(row(con, 1), "two")
        self.assertEqual(row(con, 2), "~")

    # ------------------------------------------------------------- insert

    def test_insert_text_esc(self):
        con, bus = self._run(b"ihello" + ESC)
        self.assertEqual(row(con, 0), "hello")
        self.assertIn("INSERT", row(con, 24))
        # insert mode: cursor sits after the 5 chars -> 1-based col 6
        self.assertIn("col 6", row(con, 24))

    def test_insert_esc_command_mode(self):
        # ESC exits insert, clamps onto 'o'; command-mode x then deletes it.
        # (a lone ESC consumes the next char to test for CSI, so the X
        # after ESC is pushed back and still seen by command mode)
        con, bus = self._run(b"ihello" + ESC + b"x")
        self.assertEqual(row(con, 0), "hell")
        self.assertIn("COMMAND", row(con, 24))
        self.assertIn("line 1, col 4", row(con, 24))

    def test_insert_newline_and_bs(self):
        con, bus = self._run(b"iab" + bytes([CR]) + b"cd" + BS + b"e" + ESC)
        self.assertEqual(row(con, 0), "ab")
        self.assertEqual(row(con, 1), "ce")

    def test_tab(self):
        con, bus = self._run(b"ia" + bytes([0x09]) + b"b" + ESC)
        self.assertEqual(row(con, 0), "a       b")

    # --------------------------------------------------------- motion

    def test_zero_dollar(self):
        src = b"hello\r\n\x1a"
        con, bus = self._run(b"$", filename="S.TXT", sources={"s.txt": src})
        # cursor clamped onto the last char: col 5
        self.assertIn("col 5", row(con, 24))
        con, bus = self._run(b"llllll$0", filename="S.TXT",
                            sources={"s.txt": src})
        self.assertIn("col 1", row(con, 24))

    def test_hl_jk_motion(self):
        src = b"one\r\ntwo\r\nthree\r\n\x1a"
        con, bus = self._run(b"jj", filename="S.TXT", sources={"s.txt": src})
        self.assertIn("line 3", row(con, 24))
        con, bus = self._run(b"jlhl", filename="S.TXT", sources={"s.txt": src})
        self.assertIn("line 2, col 2", row(con, 24))

    def test_w_b_e(self):
        src = b"one two three\r\n\x1a"
        con, bus = self._run(b"ww", filename="S.TXT", sources={"s.txt": src})
        self.assertIn("col 9", row(con, 24))
        con, bus = self._run(b"wwb", filename="S.TXT", sources={"s.txt": src})
        self.assertIn("col 5", row(con, 24))
        con, bus = self._run(b"e", filename="S.TXT", sources={"s.txt": src})
        # 'e' lands ON the last char of "one": col 3
        self.assertIn("col 3", row(con, 24))

    def test_G_last_line(self):
        lines = [b"line%02d" % i for i in range(1, 31)]
        src = b"\r\n".join(lines) + b"\r\n\x1a"
        con, bus = self._run(b"G", filename="BIG.TXT", sources={"big.txt": src})
        self.assertIn("line 30", row(con, 24))
        self.assertEqual(row(con, 22), "line30")

    def test_page_forward(self):
        lines = [b"line%02d" % i for i in range(1, 31)]
        src = b"\r\n".join(lines) + b"\r\n\x1a"
        con, bus = self._run(bytes([0x06]), filename="BIG.TXT",
                             sources={"big.txt": src})
        # ^F moves 23 lines: cursor line 24 is the bottom row
        self.assertIn("line 24", row(con, 24))
        self.assertEqual(row(con, 0), "line02")
        self.assertEqual(row(con, 22), "line24")

    # --------------------------------------------------------- editing

    def test_x(self):
        src = b"hello\r\n\x1a"
        con, bus = self._run(b"xx", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "llo")

    def test_X(self):
        src = b"hello\r\n\x1a"
        con, bus = self._run(b"llX", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "hllo")

    def test_dd_p(self):
        src = b"aa\r\nbb\r\ncc\r\n\x1a"
        con, bus = self._run(b"jddp", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "aa")
        self.assertEqual(row(con, 1), "cc")
        self.assertEqual(row(con, 2), "bb")

    def test_dw(self):
        src = b"one two three\r\n\x1a"
        con, bus = self._run(b"dw", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "two three")

    def test_D_and_C(self):
        src = b"abcdef\r\n\x1a"
        con, bus = self._run(b"llD", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "ab")
        con, bus = self._run(b"lllCXY" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        self.assertEqual(row(con, 0), "abcXY")

    def test_o_O(self):
        src = b"aa\r\nbb\r\n\x1a"
        con, bus = self._run(b"onew" + ESC, filename="S.TXT",
                             sources={"s.txt": src})
        self.assertEqual(row(con, 0), "aa")
        self.assertEqual(row(con, 1), "new")
        self.assertEqual(row(con, 2), "bb")
        con, bus = self._run(b"jOtop" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        self.assertEqual(row(con, 0), "aa")
        self.assertEqual(row(con, 1), "top")
        self.assertEqual(row(con, 2), "bb")

    def test_a_A_i_I(self):
        src = b"hi there\r\n\x1a"
        con, bus = self._run(b"a!" + ESC, filename="S.TXT",
                             sources={"s.txt": src})
        self.assertEqual(row(con, 0), "h!i there")
        con, bus = self._run(b"A!" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        self.assertEqual(row(con, 0), "hi there!")
        con, bus = self._run(b"wi?!" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        # w -> col 3 (0-based), i inserts before 't': "hi ?!there"
        self.assertEqual(row(con, 0), "hi ?!there")
        src2 = b"   x\r\n\x1a"
        con, bus = self._run(b"I!" + ESC, filename="S.TXT",
                            sources={"s.txt": src2})
        self.assertEqual(row(con, 0), "   !x")

    def test_r(self):
        src = b"cat\r\n\x1a"
        con, bus = self._run(b"rb", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "bat")
        con, bus = self._run(b"llr" + bytes([CR]), filename="S.TXT",
                            sources={"s.txt": src})
        self.assertEqual(row(con, 0), "ca")
        self.assertEqual(row(con, 1), "t")

    def test_J(self):
        src = b"aa\r\n  bb\r\n\x1a"
        con, bus = self._run(b"J", filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "aabb")

    def test_S(self):
        src = b"abc def\r\n\x1a"
        con, bus = self._run(b"Sxy" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        self.assertEqual(row(con, 0), "xy")

    def test_undo(self):
        con, bus = self._run(b"ihello" + ESC + b"u")
        self.assertEqual(row(con, 0), "~")   # empty buffer: vi tilde marker
        con, bus = self._run(b"ihello" + ESC + b"xu")
        self.assertEqual(row(con, 0), "hello")
        con, bus = self._run(b"u")
        self.assertIn("Nothing to undo", row(con, 23))

    # --------------------------------------------------------- search

    def test_search_forward(self):
        src = b"one one\r\ntwo two\r\n\x1a"
        con, bus = self._run(b"/two" + bytes([CR]), filename="S.TXT",
                            sources={"s.txt": src})
        self.assertIn("line 2, col 1", row(con, 24))
        con, bus = self._run(b"/two" + bytes([CR]) + b"n", filename="S.TXT",
                             sources={"s.txt": src})
        self.assertIn("line 2, col 5", row(con, 24))
        con, bus = self._run(b"/two" + bytes([CR]) + b"N", filename="S.TXT",
                            sources={"s.txt": src})
        self.assertIn("line 2, col 1", row(con, 24))

    def test_search_not_found(self):
        src = b"one\r\n\x1a"
        con, bus = self._run(b"/zzz" + bytes([CR]), filename="S.TXT",
                            sources={"s.txt": src})
        self.assertIn("Pattern not found", row(con, 23))

    def test_search_cancel(self):
        src = b"one\r\n\x1a"
        con, bus = self._run(b"/" + ESC, filename="S.TXT",
                            sources={"s.txt": src})
        self.assertIn("Cancelled", row(con, 23))

    # --------------------------------------------------------- colon cmds

    def test_wq_save(self):
        # ':w NAME' (no default name) reports the write...
        con, bus = self._run(b"ione" + bytes([CR]) + b"two" + ESC +
                             b":w TEST.TXT" + bytes([CR]))
        # "one\ntwo" has no trailing LF -> 1 line, 6 characters
        self.assertIn("Wrote 1 lines", row(con, 23))
        self.assertEqual(file_text(bus, "TEST.TXT"), "one\r\ntwo")
        # ...and ':wq' with a default name writes and exits cleanly
        con, bus = self._run(b"ione" + bytes([CR]) + b"two" + ESC +
                             b":wq" + bytes([CR]), filename="W.TXT",
                            sources={"w.txt": b""})
        self.assertFalse(bus.starved)
        self.assertEqual(file_text(bus, "W.TXT"), "one\r\ntwo")

    def test_w_name(self):
        con, bus = self._run(b"iabc" + ESC + b":w TEST.TXT" + bytes([CR]))
        self.assertEqual(file_text(bus, "TEST.TXT"), "abc")

    def test_q_refusal_and_qbang(self):
        con, bus = self._run(b"ijunk" + ESC + b":q" + bytes([CR]))
        self.assertIn("No write since last change", row(con, 23))
        self.assertIsNone(file_text(bus, "JUNK.TXT"))
        con, bus = self._run(b"ijunk" + ESC + b":q!" + bytes([CR]))
        self.assertFalse(bus.starved)        # exited via warm boot
        self.assertIsNone(file_text(bus, "JUNK.TXT"))

    def test_ZZ(self):
        con, bus = self._run(b"ikept" + ESC + b"ZZ", filename="K.TXT",
                             sources={"k.txt": b""})
        self.assertEqual(file_text(bus, "K.TXT"), "kept")

    def test_colon_unknown(self):
        con, bus = self._run(b":foo" + bytes([CR]))
        self.assertIn("Not an editor command", row(con, 23))

    # --------------------------------------------------------- misc

    def test_modified_flag(self):
        con, bus = self._run(b"istuff" + ESC)
        self.assertIn("[Modified]", row(con, 24))

    def test_ctrl_g_position(self):
        src = b"alpha beta\r\n\x1a"
        con, bus = self._run(bytes([G]) + b"$" + bytes([G]), filename="S.TXT",
                             sources={"s.txt": src})
        # '$' clamps onto the last char (10th) -> 1-based col 10
        self.assertIn("line 1, col 10", row(con, 23))

    def test_arrows(self):
        src = b"hello\r\nworld\r\n\x1a"
        # left arrow at col 1 stays; insert X at the start
        con, bus = self._run(ESC + b"[D" + b"iX" + ESC, filename="S.TXT",
                             sources={"s.txt": src})
        self.assertEqual(row(con, 0), "Xhello")
        # down to line 2, right onto 'o' (col 2), X deletes 'w',
        # iZ inserts before 'o' -> "Zorld"
        con, bus = self._run(ESC + b"[B" + ESC + b"[C" + b"X" + b"iZ" + ESC,
                             filename="S.TXT", sources={"s.txt": src})
        self.assertEqual(row(con, 0), "hello")
        self.assertEqual(row(con, 1), "Zorld")

    def test_dollar_line_prints(self):
        # a line containing '$' must still render (per-char path)
        con, bus = self._run(b"i50$and50" + ESC)
        self.assertEqual(row(con, 0), "50$and50")

    def test_save_round_trip(self):
        con, bus = self._run(b"ialpha beta" + bytes([CR]) + b"gamma" + ESC +
                             b":w RT.TXT" + bytes([CR]) + b":q" + bytes([CR]))
        src = file_bytes(bus, "RT.TXT")
        self.assertIsNotNone(src)
        con2, bus2 = self._run(b"", filename="RT.TXT",
                               sources={"rt.txt": src})
        self.assertEqual(row(con2, 0), "alpha beta")
        self.assertEqual(row(con2, 1), "gamma")
        self.assertIn("VI80 RT.TXT", row(con2, 24))
        self.assertIn("Read 2 lines", row(con2, 23))


if __name__ == "__main__":
    unittest.main(verbosity=2)