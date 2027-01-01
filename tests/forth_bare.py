#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""forth_bare.py — bare-8080 battery for SYNTON 80 (no CP/M, stub BDOS).

Assembles forth/synton80.asm, loads it at 0100h on a flat 64K bus with a
stub BDOS (jmp at 0005h, ret at 0F000h), boots it once and then feeds
source lines one at a time through the BDOS-10 line-input convention
(len at 0081h, text at 0082h), collecting the BDOS-2 console output for
each line.  Dictionary state (and BASE) persists across lines, like a
real session.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "tools"))

from cpmw.i8080 import I8080                       # noqa: E402
from tools.asm80 import Assembler                 # noqa: E402

STEP_BUDGET = 30_000_000


class FlatBus:
    def __init__(self, size=0x10000):
        self.mem = bytearray(size)

    def read_mem(self, addr):
        return self.mem[addr & 0xFFFF]

    def write_mem(self, addr, val):
        self.mem[addr & 0xFFFF] = val & 0xFF


class ForthHarness:
    """Bare-8080 SYNTON 80 harness with a stubbed BDOS."""

    def __init__(self, asm_path=None):
        asm_path = asm_path or os.path.join(ROOT, "forth", "synton80.asm")
        asm = Assembler()
        asm.assemble(asm_path, 0x0100)
        self.bus = FlatBus()
        for start, data in asm.segments:
            self.bus.mem[start:start + len(data)] = data
        self.cpu = I8080(self.bus)
        self.bus.write_mem(0x0005, 0xC3)           # jmp 0F000h
        self.bus.write_mem(0x0006, 0x00)
        self.bus.write_mem(0x0007, 0xF0)
        self.bus.write_mem(0xF000, 0xC9)           # ret
        self.lines = []
        self.keys = []
        self.out = bytearray()
        self.halted = False
        self.steps = 0
        self.cpu.pc = 0x0100
        self.cpu.sp = 0xDE00
        self.boot()

    def boot(self):
        """Cold start: run until the first line-input request."""
        self.out = bytearray()
        self._run_until_input()

    def _run_until_input(self):
        cpu = self.cpu
        while self.steps < STEP_BUDGET:
            if cpu.pc == 0xF000:
                if self._bdos():
                    return
                continue
            if cpu.pc == 0x0000:
                self.halted = True                # BYE: warm boot
                return
            cpu.step()
            self.steps += 1
        raise RuntimeError("SYNTON 80 bare run exceeded step budget")

    def _bdos(self):
        """Handle one BDOS call; True if it was an unsatisfiable line
        input request (no more lines)."""
        cpu = self.cpu
        fn = cpu.c
        if fn == 10:                               # buffered line input
            if not self.lines:
                self.halted = True
                return True                       # leave the call pending
            line = self.lines.pop(0)
            assert isinstance(line, bytes)
            self.bus.write_mem(0x0081, len(line))
            for i, ch in enumerate(line):
                self.bus.write_mem(0x0082 + i, ch)
        elif fn == 2:                              # console output
            self.out.append(cpu.e)
        elif fn == 1:                              # console input
            cpu.a = self.keys.pop(0) if self.keys else 0x1A
        cpu.step()                                 # execute the stub `ret`
        return False

    def feed(self, lines):
        """Feed source lines; return the console output for all of them."""
        if isinstance(lines, bytes):
            lines = [lines]
        self.lines.extend(lines)
        self.halted = False
        n0 = len(self.out)
        self._run_until_input()
        return bytes(self.out[n0:])


# --------------------------------------------------------------- battery
# Lines run in ONE session; BASE and definitions persist.
BATTERY = [
    (b"1 2 + . CR", b"3 \r\n"),
    (b"0 5 - . CR", b"-5 \r\n"),
    (b": SQUARE DUP * ; 7 SQUARE . CR", b"OK\r\n49 \r\n"),
    (b": CNT 5 0 DO I . SPACE LOOP CR ; CNT", b"OK\r\n0  1  2  3  4  \r\n"),
    (b"0 VARIABLE V1 42 V1 ! V1 @ . CR", b"42 \r\n"),
    (b': T 10 3 > IF ." YES" ELSE ." NO" THEN CR ; T', b"OK\r\nYES\r\n"),
    (b': T2 3 10 > IF ." YES" ELSE ." NO" THEN CR ; T2', b"OK\r\nNO\r\n"),
    (b": F 0 BEGIN 1+ DUP 5 = UNTIL . CR ; F", b"OK\r\n5 \r\n"),
    (b"12 34 * . CR", b"408 \r\n"),
    (b"100 7 /MOD . . CR", b"14 2 \r\n"),
    (b"16 BASE ! FF . CR", b"255 \r\n"),
    (b"0A BASE ! 32767 . CR", b"32767 \r\n"),
    (b"7 CONSTANT SEVEN SEVEN . CR", b"7 \r\n"),
    (b"1 2 SWAP . . CR", b"1 2 \r\n"),
    (b"1 2 3 ROT . . . CR", b"?\r\n"),
    (b"5 DUP + . CR", b"10 \r\n"),
    (b"10 2 / . CR", b"5 \r\n"),
    (b"17 5 MOD . CR", b"2 \r\n"),
    (b"3 4 < . CR", b"1 \r\n"),
    (b"4 3 < . CR", b"0 \r\n"),
    (b"-3 0 < . CR", b"1 \r\n"),
    (b"3 4 - ABS . CR", b"1 \r\n"),
    (b": D2 2 0 DO 7 . LOOP CR ; D2", b"OK\r\n7 7 \r\n"),
    (b": D3 0 0 DO 7 . LOOP CR ; D3", b"OK\r\n\r\n"),
    (b"1 2 3 ROT . . . CR", b"?\r\n"),
    (b"10 BASE !", b""),
    (b"HELO", b"?\r\n"),
]


def main():
    harness = ForthHarness()
    banner = bytes(harness.out)
    want_banner = b"SYNTON 80 CP/M 2.2\r\n"
    failures = 0
    if banner != want_banner:
        failures += 1
        print("FAIL banner: got %r" % banner)
    for src, want in BATTERY:
        try:
            got = harness.feed(src)
        except RuntimeError as exc:
            got = b"<hang: %s>" % str(exc).encode()
        ok = got == want
        if not ok:
            failures += 1
        print("%s %-44r -> %r" % ("PASS" if ok else "FAIL", src, got))
    # BYE must jump to 0000h (warm boot)
    harness.feed(b"BYE")
    print("%s BYE jumps to 0000h" % ("PASS" if harness.halted else "FAIL"))
    if not harness.halted:
        failures += 1
    print("forth_bare: %d failure(s)" % failures)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())