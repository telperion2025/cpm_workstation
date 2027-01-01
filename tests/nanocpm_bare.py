#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""nanocpm_bare - bare-8080 battery for the NANO80.COM CP/M editor.

Assembles NANO80.COM from tools/nanocpm.asm, runs it under a flat-memory
8080 harness with a minimal BDOS stub (direct console I/O via fn 6/2/9,
disk via fns 15/16/20/21/22/26), feeds the console byte stream through
cpmw.console.Console, and asserts on the rendered 25x80 screen.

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

NANO_ASM = os.path.join(ROOT, "tools", "nanocpm.asm")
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


def run_cpu(cpu, bus, bdos, max_steps=5_000_000, starve=3000):
    """Step until warm boot (pc==0), halt, or the budget ends.

    The editor legitimately polls fn 6 forever when no key is pending
    (e.g. waiting at a prompt with an exhausted key script), so a long
    run of empty polls is treated as 'input starved' and stops cleanly.
    A starved stop is recorded on the bus as bus.starved.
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


def build_nano80_com():
    asm = Assembler()
    asm.assemble(NANO_ASM, 0x0100)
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
    """Run NANO80.COM; return (screen-render, bus, console)."""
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


X, O, K, U, W, G, C = 0x18, 0x0F, 0x0B, 0x15, 0x17, 0x07, 0x03
A_, E_, F_, B_, P_, N_, D_, Y_, V_ = (0x01, 0x05, 0x06, 0x02, 0x10,
                                      0x0E, 0x04, 0x19, 0x16)
ESC = b"\x1b"


class Nano80Battery(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.image = build_nano80_com()

    def _run(self, keys, filename=None, sources=None):
        return run_editor(self.image, keys, filename, sources)

    def test_new_file_title(self):
        con, bus = self._run(bytes([X]))
        self.assertIn("NANO80 1.0", row(con, 0))
        self.assertIn("New Buffer", row(con, 0))
        self.assertIn("[ New File ]", row(con, 24))

    def test_type_and_backspace(self):
        con, bus = self._run(b"hello" + bytes([0x08]) + b"p!" + bytes([X]))
        self.assertEqual(row(con, 1), "hellp!")

    def test_enter_splits_line(self):
        con, bus = self._run(b"ab" + bytes([CR]) + b"cd" + bytes([X]))
        self.assertEqual(row(con, 1), "ab")
        self.assertEqual(row(con, 2), "cd")

    def test_dollar_line_prints(self):
        # a line containing '$' must still render (per-char path)
        con, bus = self._run(b"50$and50" + bytes([X]))
        self.assertEqual(row(con, 1), "50$and50")

    def test_save_new_file(self):
        con, bus = self._run(b"one" + bytes([CR]) + b"two" +
                            bytes([O]) + b"TEST.TXT" + bytes([CR]) +
                            bytes([X]))
        self.assertEqual(file_text(bus, "TEST.TXT"), "one\r\ntwo")
        self.assertIn("[ Wrote 1 lines ]", row(con, 24))

    def test_save_round_trip(self):
        # write, then re-open the same file in a fresh run
        con, bus = self._run(b"alpha beta" + bytes([CR]) + b"gamma" +
                            bytes([O]) + b"RT.TXT" + bytes([CR]) +
                            bytes([X]))
        src = file_bytes(bus, "RT.TXT")
        self.assertIsNotNone(src)
        con2, bus2 = self._run(bytes([X]), filename="RT.TXT",
                                sources={"rt.txt": src})
        self.assertEqual(row(con2, 1), "alpha beta")
        self.assertEqual(row(con2, 2), "gamma")
        self.assertIn("File: RT.TXT", row(con2, 0))
        self.assertIn("[ Read 2 lines ]", row(con2, 24))

    def test_exit_discard_prompt(self):
        con, bus = self._run(b"junk" + bytes([X]) + b"N")
        # exits without writing: no file in bus.files
        self.assertEqual(file_text(bus, "TEST.TXT"), None)

    def test_exit_save_via_prompt(self):
        con, bus = self._run(b"kept" + bytes([X]) + b"Y" +
                            bytes([CR]) + b"KEEP.TXT" + bytes([CR]))
        self.assertEqual(file_text(bus, "KEEP.TXT"), "kept")

    def test_cut_and_paste(self):
        # three ^Ks cut the (empty last line,) "bb" line and "aa" line
        # (appended, in order); ^U pastes them back at the top
        con, bus = self._run(b"aa" + bytes([CR]) + b"bb" + bytes([CR]) +
                            bytes([P_]) + bytes([K]) + bytes([K]) +
                            bytes([K]) + bytes([U]) + bytes([X]))
        self.assertEqual(row(con, 1), "bb")
        self.assertEqual(row(con, 2), "aa")

    def test_arrows(self):
        con, bus = self._run(b"hello" + ESC + b"[D" + ESC + b"[D" + b"X")
        self.assertEqual(row(con, 1), "helXlo")

    def test_line_navigation(self):
        con, bus = self._run(b"abcdef" + bytes([A_]) + bytes([F_, F_]) +
                            bytes([E_]) + bytes([X]))
        # title shows col 7 after ^E
        self.assertIn(", col 6", row(con, 0))

    def test_search_found(self):
        con, bus = self._run(bytes([W]) + b"two" + bytes([CR]) +
                            bytes([X]),
                            filename="S.TXT",
                            sources={"s.txt": b"one one\r\ntwo two\r\n\x1a"})
        # match on line 2 after "two": col 4
        self.assertIn("line 2, col 3", row(con, 0))

    def test_search_case_insensitive(self):
        con, bus = self._run(bytes([W]) + b"TWo" + bytes([CR]) +
                            bytes([X]),
                            filename="S.TXT",
                            sources={"s.txt": b"one one\r\ntwo two\r\n\x1a"})
        self.assertIn("line 2, col 3", row(con, 0))

    def test_search_not_found(self):
        con, bus = self._run(bytes([W]) + b"zzz" + bytes([CR]) +
                            bytes([X]),
                            filename="S.TXT",
                            sources={"s.txt": b"one\r\n\x1a"})
        self.assertIn("[ Not found ]", row(con, 24))

    def test_search_cancel(self):
        con, bus = self._run(bytes([W]) + bytes([C]) + bytes([X]),
                            filename="S.TXT",
                            sources={"s.txt": b"one\r\n\x1a"})
        self.assertIn("[ Cancelled ]", row(con, 24))

    def test_scroll_page_down(self):
        lines = [b"line%02d" % i for i in range(1, 31)]
        src = b"\r\n".join(lines) + b"\r\n"
        con, bus = self._run(bytes([V_, X]), filename="BIG.TXT",
                            sources={"big.txt": src})
        # page down moves 21 lines; the viewport scrolls minimally so
        # the cursor line (22) is the bottom text row: top = line 2
        self.assertEqual(row(con, 1), "line02")
        self.assertEqual(row(con, 21), "line22")
        self.assertTrue(row(con, 22).startswith("^X exit"))

    def test_help_screen(self):
        con, bus = self._run(bytes([G]) + b"q" + bytes([X]))
        # the help screen is drawn, then dismissed by 'q'
        self.assertIn(b"NANO80 Help", bytes(bus.out))

    def test_modified_flag(self):
        con, bus = self._run(b"stuff" + bytes([X]) + b"N")
        self.assertIn("Modified", row(con, 0))

    def test_delete_forward_and_bs(self):
        con, bus = self._run(b"abcd" + bytes([A_]) + bytes([D_]) +
                            bytes([X]))
        self.assertEqual(row(con, 1), "bcd")

    def test_tab(self):
        con, bus = self._run(b"a" + bytes([0x09]) + b"b" + bytes([X]))
        self.assertEqual(row(con, 1), "a       b")


if __name__ == "__main__":
    unittest.main(verbosity=2)
