#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""pascalcpm_bare - bare-8080 battery for the PAS80.COM CP/M Pascal compiler.

Assembles PAS80.COM (stamping the runtime blob first), runs it under a
flat-memory 8080 harness with a minimal BDOS stub, captures the .COM
image it writes, re-runs that image in a fresh harness, and compares
the console output against the expected bytes for each program in
tests/cc80/*.c.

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
from tools.pascalgen import main as pascalgen_main    # noqa: E402
from tools.asm80 import Assembler                 # noqa: E402

PAS80_ASM = os.path.join(ROOT, "tools", "pascalcpm.asm")
PAS80_DIR = os.path.join(ROOT, "tests", "pascal")
BDOS_RET = 0xF000         # ret stub target; pc==0xF000 = BDOS call
DMA_DEFAULT = 0x0080
FCB_BASE = 0x005C         # default FCB area (cmd tail FCBs)


def fill(mem, start, data):
    """Per-byte memory fill (slice assignment corrupts this sandbox)."""
    for i, v in enumerate(data):
        mem[(start + i) & 0xFFFF] = v & 0xFF


class FlatBus:
    """Flat 64K memory + console capture + BDOS record file emulation."""

    def __init__(self):
        self.mem = bytearray(0x10000)
        self.out = bytearray()
        self.keys = []
        # emulated disk files, keyed by FCB address
        # each: {"data": bytes, "pos": int, "name": str}
        self.files = {}
        self._dma = DMA_DEFAULT

    # ---- CPU bus interface -------------------------------------------
    def read_mem(self, p):
        return self.mem[p & 0xFFFF]

    def write_mem(self, p, v):
        self.mem[p & 0xFFFF] = v & 0xFF

    def port_in(self, p):
        return 0

    def port_out(self, p, v):
        pass

    # ---- helpers ------------------------------------------------------
    def poke(self, start, data):
        fill(self.mem, start, data)

    def fcb_name(self, fcb):
        """Parse 8.3 name from an FCB (drive byte ignored)."""
        raw = bytes(self.mem[(fcb + i) & 0xFFFF] & 0x7F for i in range(1, 12))
        name = raw[0:8].decode("latin-1").rstrip()
        ext = raw[8:11].decode("latin-1").rstrip()
        return name + ("." + ext if ext else "")

    def _alloc_fcb(self):
        return 0x0200 + 0x40 * (len(self.files) % 8)


class BDOS:
    """Minimal BDOS dispatcher, driven from the pc==0xF000 intercept."""

    def __init__(self, bus):
        self.bus = bus
        self.image = bytearray()   # captured output .COM image

    def call(self, cpu):
        fn = cpu.c
        bus = self.bus
        if fn == 1:                       # console input (echo-less)
            cpu.a = bus.keys.pop(0) if bus.keys else 0x1A
        elif fn == 2:                      # console output
            bus.out.append(cpu.e)
        elif fn == 9:                      # print string until '$'
            p = cpu.de
            while True:
                c = bus.mem[p & 0xFFFF]
                if c == 0x24:
                    break
                bus.out.append(c)
                p += 1
        elif fn == 15:                     # open file
            fcb = cpu.de
            name = bus.fcb_name(fcb)
            if name.lower() in self.sources:
                data = self.sources[name.lower()]
                bus.files[fcb] = {"data": data, "pos": 0, "name": name}
                cpu.a = 0
            else:
                cpu.a = 0xFF
        elif fn == 16:                      # close file
            cpu.a = 0
        elif fn == 20:                      # read sequential
            fcb = cpu.de
            f = bus.files.get(fcb)
            if f is None or f["pos"] >= len(f["data"]):
                # CP/M EOF: zero the record, return 1
                bus.poke(bus._dma, bytes(128))
                cpu.a = 1
            else:
                chunk = f["data"][f["pos"]:f["pos"] + 128]
                rec = chunk + bytes(128 - len(chunk))
                bus.poke(bus._dma, rec)
                f["pos"] += 128
                cpu.a = 0
        elif fn == 21:                      # write sequential
            fcb = cpu.de
            f = bus.files.get(fcb)
            if f is None:
                f = {"data": bytearray(), "pos": 0, "name": bus.fcb_name(fcb)}
                bus.files[fcb] = f
            f["data"] += bytes(bus.mem[bus._dma:bus._dma + 128])
            cpu.a = 0
        elif fn == 22:                      # make file
            fcb = cpu.de
            name = bus.fcb_name(fcb)
            bus.files[fcb] = {"data": bytearray(), "pos": 0, "name": name}
            cpu.a = 0
        elif fn == 26:                      # set DMA
            bus._dma = cpu.de
        else:
            cpu.a = 0xFF
        return None

    sources = {}       # name -> source bytes, set per test


def run_cpu(cpu, bus, bdos, max_steps=2_000_000):
    """Step until warm boot (pc==0), halt, or the step budget ends."""
    cpu.halted = False
    steps = 0
    while True:
        if cpu.pc == BDOS_RET:
            bdos.call(cpu)
            cpu.step()          # execute the `ret`
            continue
        if cpu.halted or cpu.pc == 0:
            break
        cpu.step()
        steps += 1
        if steps > max_steps:
            raise RuntimeError("runaway execution at pc=0x%04X" % cpu.pc)
    return steps


def make_harness(image, at=0x0100):
    """Bus + CPU with the image loaded and the BDOS stub in place."""
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")                       # ret
    bus.poke(at, image)
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = at
    return bus, cpu


def build_pas80_com():
    """cc80gen.main + asm80 assemble of tools/cc80cpm.asm."""
    pascalgen_main([])
    asm = Assembler()
    asm.assemble(PAS80_ASM, 0x0100)
    lo, flat = asm.flat()
    return flat


def compile_program(pas80_com, source_name, source):
    """Run PAS80.COM on one source; return the emitted image bytes."""
    bus, cpu = make_harness(pas80_com)
    bdos = BDOS(bus)
    name, _, ext = source_name.partition(".")
    name = name[:8]   # FCB truncates to 8
    bdos.sources = {(name + "." + ext).lower(): source}
    # we poke the source name into the FCB the compiler will open.
    fcb = FCB_BASE           # primary FCB (CCP convention: 005Ch)
    fcb_bytes = bytearray(12)
    fcb_bytes[0] = 0
    fcb_bytes[1:1 + len(name)] = name.upper().ljust(8)[:8].encode()
    fcb_bytes[9:9 + len(ext)] = ext.upper().ljust(3)[:3].encode()
    bus.poke(fcb, bytes(fcb_bytes))
    run_cpu(cpu, bus, bdos)
    # find the written file among the emulated FCBS
    for f in bus.files.values():
        if f["data"] and f["name"].upper().endswith(".COM"):
            return bytes(f["data"]).rstrip(b"\x00") or bytes(f["data"])
    raise AssertionError("PAS80 produced no .COM image (sources: %r, out=%r)"
                         % (source_name, bytes(bus.out[:120])))


def run_program(image, keys=b""):
    """Run an emitted .COM image; return its console output."""
    bus, cpu = make_harness(image)
    bus.keys = list(keys)
    bdos = BDOS(bus)
    run_cpu(cpu, bus, bdos, max_steps=5_000_000)
    return bytes(bus.out)


# ---- programs and expectations ------------------------------------------

PROGRAMS = {
    "hello": (b"Hello, Pascal!\r\n", b""),
    "arith": (b"14 3 2 -5\r\n", b""),
    "negcmp": (b"LTGTNE\r\n", b""),
    "var": (b"42\r\n", b""),
    "constvar": (b"42 -3\r\n", b""),
    "ifelse": (b"yes\r\ngood\r\n", b""),
    "while": (b"0 1 2 3 4 \r\n", b""),
    "repeat": (b"-2\r\n", b""),
    "forto": (b"12345\r\n", b""),
    "fordownto": (b"321\r\n", b""),
    "foreval": (b"123\r\n", b""),
    "proc": (b"n=5\r\n", b""),
    "func": (b"49\r\n", b""),
    "arr": (b"1 4 9 16 25 \r\n", b""),
    "sieve": (b"25\r\n", b""),
    "logic": (b"ABC\r\n", b""),
    "chars": (b"xy\r\n", b""),
    "comments": (b"ok\r\n", b""),
    "read": (b"Q\r\n", b"Q"),
    "echo": (b"hi.", b"hi.\r"),
    "noparen": (b"p\r\n", b""),
    "strwrite": (b"one two\r\n", b""),
}


class PAS80Battery(unittest.TestCase):
    """One test per program; the compiler image is built once."""

    pas80_com = None

    @classmethod
    def setUpClass(cls):
        cls.pas80_com = build_pas80_com()

    def _compile_and_run(self, name):
        src_path = os.path.join(PAS80_DIR, name + ".pas")
        with open(src_path, "rb") as f:
            source = f.read()
        expected, keys = PROGRAMS[name]
        image = compile_program(self.pas80_com, name.upper() + ".PAS", source)
        self.assertTrue(len(image) > 8, "emitted image too small")
        out = run_program(image, keys)
        self.assertEqual(out, expected,
                         "output mismatch for %s:\n got: %r\nwant: %r"
                         % (name, out, expected))


def _add_tests():
    for pname in sorted(PROGRAMS):
        def test(self, n=pname):
            self._compile_and_run(n)
        setattr(PAS80Battery, "test_" + pname, test)


_add_tests()


if __name__ == "__main__":
    unittest.main(verbosity=2)
