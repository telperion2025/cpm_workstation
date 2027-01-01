#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""forth_smoke.py — SYNTON 80 on the real cpmw CP/M 2.2 machine.

Builds FORTH.COM from forth/synton80.asm, round-trips it through a CP/M
floppy image (cpmfs put/get, byte-identical), boots the machine, runs the
interpreter from the CCP, feeds it a short session and checks that BYE
warm-boots cleanly back to the "A>" prompt.
"""
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "tools"))

from cpmw import disks                              # noqa: E402
from cpmw.machine import make_machine               # noqa: E402
from tools.asm80 import Assembler                  # noqa: E402

STEP_BUDGET = 30_000_000
LINE_BUDGET = 12_000_000


def build_forth(path):
    asm = Assembler()
    asm.assemble(os.path.join(ROOT, "forth", "synton80.asm"), 0x0100)
    img = bytearray(0x10000)
    for start, data in asm.segments:
        img[start:start + len(data)] = data
    with open(path, "wb") as f:
        f.write(img[0x0100:asm_end(asm)])
    return bytes(img[0x0100:asm_end(asm)])


def asm_end(asm):
    return max(start + len(data) for start, data in asm.segments)


def main():
    failures = 0
    tmp = tempfile.mkdtemp()

    def check(label, ok, detail=""):
        nonlocal failures
        print("%s %s %s" % ("PASS" if ok else "FAIL", label, detail))
        if not ok:
            failures += 1

    # build the system image if needed
    if not os.path.exists(os.path.join(ROOT, "assets", "cpm_sys.bin")):
        r = subprocess.run([sys.executable, "tools/build.py"], cwd=ROOT)
        assert r.returncode == 0

    # 1. assemble FORTH.COM
    com = os.path.join(tmp, "FORTH.COM")
    data = build_forth(com)
    check("assemble FORTH.COM", len(data) > 3000, "(%d bytes)" % len(data))

    # 2. disk round-trip
    img = os.path.join(tmp, "a.img")
    disks.format_image(img, disks.FLOPPY)
    r = subprocess.run([sys.executable, "tools/cpmfs.py", img,
                        "put", "FORTH.COM", com], cwd=ROOT)
    check("cpmfs put FORTH.COM", r.returncode == 0)
    got = os.path.join(tmp, "got.bin")
    r = subprocess.run([sys.executable, "tools/cpmfs.py", img,
                        "get", "FORTH.COM", got], cwd=ROOT)
    # CP/M stores only record counts: the fetched file is padded to a
    # 128-byte record boundary with slack beyond the real length.
    padded = -(-len(data) // 128) * 128
    g = open(got, "rb").read()
    round_ok = (r.returncode == 0 and len(g) == padded
                and g[:len(data)] == data)
    check("cpmfs round-trip byte-identical", round_ok,
          "(%d bytes, padded to %d)" % (len(data), padded))

    # 3. boot and run FORTH
    with open(os.path.join(ROOT, "assets", "cpm_sys.bin"), "rb") as f:
        sysimg = f.read()
    m = make_machine(sysimg, bios_base=0xF600,
                     disk_a=disks.load_drive(img, disks.FLOPPY))
    m.boot(0xF600)
    m.run(steps=1_000_000)
    cap = bytes(m.console.capture)
    check("boots to A>", cap.endswith(b"A>"))

    n0 = len(m.console.capture)
    m.type_keys("FORTH\r")
    m.run(steps=STEP_BUDGET)
    out = bytes(m.console.capture[n0:])
    check("FORTH banner", b"SYNTON 80 CP/M 2.2" in out, out[:60].decode("latin1"))

    def feed(line):
        n = len(m.console.capture)
        m.type_keys(line + "\r")
        m.run(steps=LINE_BUDGET)
        return bytes(m.console.capture[n:])

    # 4. a short session
    out = feed(": SQR DUP * ; 7 SQR . CR")
    check("colon definition + execution", b"OK" in out and b"49" in out,
          out.decode("latin1")[:60])
    out = feed("0 VARIABLE V 21 2 * V ! V @ . CR")
    check("VARIABLE", b"42" in out, out.decode("latin1")[:60])
    out = feed("5 CONSTANT FIVE FIVE . CR")
    check("CONSTANT", b"5" in out, out.decode("latin1")[:60])
    out = feed("BYE")
    check("BYE warm-boots to A>", out.rstrip().endswith(b"A>"),
          out.decode("latin1")[:60])

    print("forth_smoke: %d failure(s)" % failures)
    return 1 if failures else 0


if __name__ == "__main__":
    t0 = time.time()
    rc = main()
    print("(%.1fs)" % (time.time() - t0))
    sys.exit(rc)