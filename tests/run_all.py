#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""run_all.py — CPM_Workstation test runner.

Builds the system image, then runs every suite in tests/. Each suite is a
function `test_xxx(t)` using the tiny checker below. Exit 0 = all green.
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "tools"))
os.chdir(ROOT)

import tools.build as build_mod            # noqa: E402
from cpmw import disks                      # noqa: E402
from cpmw.i8080 import I8080                # noqa: E402
from cpmw.machine import make_machine      # noqa: E402

PASS, FAIL = [], []


class T:
    def eq(self, label, got, want):
        if got == want:
            PASS.append(label)
        else:
            FAIL.append("%s: got %r want %r" % (label, got, want))

    def true(self, label, cond):
        self.eq(label, bool(cond), True)


# --------------------------------------------------------------- helpers
def fresh_machine(tmp, with_b=False, with_c=True, hello=False, bnktest=False):
    import subprocess
    img_a = os.path.join(tmp, "a.img")
    disks.format_image(img_a, disks.FLOPPY)
    kwargs = {"disk_a": disks.load_drive(img_a, disks.FLOPPY)}
    if with_b:
        img_b = os.path.join(tmp, "b.img")
        disks.format_image(img_b, disks.FLOPPY)
        kwargs["disk_b"] = disks.load_drive(img_b, disks.FLOPPY)
    if with_c:
        img_c = os.path.join(tmp, "c.img")
        disks.format_image(img_c, disks.HARDDISK)
        kwargs["disk_c"] = disks.load_drive(img_c, disks.HARDDISK)
    for prog in ([("HELLO.COM", "hello.com")] if hello else []) + \
                 ([("BNKTEST.COM", "bnktest.com")] if bnktest else []):
        src = os.path.join("tests", prog[1])
        r = subprocess.run([sys.executable, "tools/cpmfs.py", img_a,
                            "put", prog[0], src])
        assert r.returncode == 0
        kwargs["disk_a"] = disks.load_drive(img_a, disks.FLOPPY)
    with open("assets/cpm_sys.bin", "rb") as f:
        sysimg = f.read()
    m = make_machine(sysimg, bios_base=0xF600, **kwargs)
    m.boot(0xF600)
    return m, img_a


def run_keys(m, keys, budget=4_000_000):
    """Run until the prompt returns after typing keys; return new capture."""
    cap = m.console.capture
    n0 = len(cap)
    m.type_keys(keys)
    m.run(steps=budget)
    return bytes(cap[n0:])


# --------------------------------------------------------------- suites
def test_i8080_core(t):
    class Bus:
        def read_mem(self, a):
            return self.mem[a]

        def write_mem(self, a, v):
            self.mem[a] = v
    bus = Bus()
    bus.mem = bytearray(0x10000)
    cpu = I8080(bus)

    def run(code, a=0, b=0, c=0, d=0, e=0, h=0, l=0):
        bus.mem[0x100:0x100 + len(code)] = bytes(code)
        cpu.pc, cpu.sp = 0x100, 0xFF00
        cpu.a, cpu.b, cpu.c, cpu.d, cpu.e = a, b, c, d, e
        cpu.set_hl(h) if hasattr(cpu, "set_hl") else None
        cpu.h, cpu.l = h, l
        for _ in range(10):
            cpu.step()
        return cpu

    # SUI must write A and set Z (the original bug)
    r = run([0x3E, 0x20, 0xD6, 0x20], a=0)      # mvi a,20h / sui 20h
    t.eq("sui writes A", r.a, 0)
    t.eq("sui sets Z", r.zf, 1)
    r = run([0x3E, 0x30, 0xD6, 0x11])           # 30h-11h=1Fh
    t.eq("sui result", r.a, 0x1F)
    # SUB / SBB write A
    r = run([0x3E, 0x40, 0x90, 0x99], b=0x10, c=0x05)  # sub b / sbb c
    t.eq("sub+sbb result", r.a, (0x40 - 0x10 - 0x05) & 0xFF)
    # CPI must NOT alter A
    r = run([0x3E, 0x41, 0xFE, 0x41], a=0)
    t.eq("cpi preserves A", r.a, 0x41)
    t.eq("cpi equal sets Z", r.zf, 1)
    # DAD SP / SPHL / XTHL / PCHL smoke
    bus.mem[0x200:0x204] = bytes([0x21, 0x34, 0x12, 0xC9])  # lxi h / ret
    cpu2 = I8080(bus)
    cpu2.pc, cpu2.sp = 0x200, 0x8000
    bus.mem[0x8000:0x8002] = bytes([0x00, 0x90])
    cpu2.step()                                  # lxi h,1234h
    t.eq("lxi h", cpu2.hl, 0x1234)
    cpu2.step()                                  # ret -> 9000h
    t.eq("ret", cpu2.pc, 0x9000)


def test_disks(t):
    tmp = tempfile.mkdtemp()
    img = os.path.join(tmp, "a.img")
    d = disks.format_image(img, disks.FLOPPY)
    t.eq("floppy size", len(d.image), 256256)
    t.eq("floppy E5 fill", d.image[0], 0xE5)
    # port protocol roundtrip: track 5, sector 3, write and read back
    for port, val in ((0xD1, 5), (0xD2, 0), (0xD3, 3)):
        d.port_write(port, val)
    d.port_write(0xD4, 2)                        # write cmd
    for b in b"PORT-TEST":
        d.data_write_byte(b)
    d.port_write(0xD4, 1)                        # read cmd
    got = bytes(d.port_read(0xD6) for _ in range(9))
    t.eq("disk sector roundtrip", got, b"PORT-TEST")
    # invalid sector -> status FF
    d.port_write(0xD3, 0)
    d.port_write(0xD4, 1)
    t.eq("bad sector status", d.port_read(0xD5), 0xFF)
    # hard disk geometry
    t.eq("hard disk size", disks.HARDDISK["size"], 5242880)


def test_boot_gate(t):
    tmp = tempfile.mkdtemp()
    m, _ = fresh_machine(tmp)
    m.run(steps=300_000)
    cap = bytes(m.console.capture)
    t.true("boots to A> prompt", cap.endswith(b"A>"))
    t.true("no BDOS error at boot", b"Bdos Err" not in cap)


def test_ccp_gate(t):
    tmp = tempfile.mkdtemp()
    m, _ = fresh_machine(tmp, with_b=True, hello=True)
    m.run(steps=300_000)
    out = run_keys(m, "DIR\r")
    t.true("DIR lists HELLO.COM", b"HELLO    COM" in out)
    out = run_keys(m, "HELLO\r")
    t.true("HELLO runs", b"HELLO FROM CPM WORKSTATION" in out)
    t.true("back to prompt", out.endswith(b"A>"))
    # drive switching both ways, 5MB C:
    t.true("C: select", run_keys(m, "C:\r").endswith(b"C>"))
    t.true("C: DIR", b"NO FILE" in run_keys(m, "DIR\r"))
    t.true("A: back", run_keys(m, "A:\r").endswith(b"A>"))
    # empty-disk DIR
    out = run_keys(m, "DIR B:\r")
    t.true("B: empty NO FILE", b"NO FILE" in out)


def test_save_erase(t):
    tmp = tempfile.mkdtemp()
    m, img_a = fresh_machine(tmp)
    m.run(steps=300_000)
    run_keys(m, "SAVE 1 TESTSAVE.COM\r")
    disks.save_drive(m.drives[0])
    import subprocess
    r = subprocess.run([sys.executable, "tools/cpmfs.py", img_a, "dir"],
                       capture_output=True, text=True)
    t.true("SAVE visible to cpmfs", "TESTSAVE" in r.stdout)
    out = run_keys(m, "DIR\r")
    t.true("SAVE visible to DIR", b"TESTSAVE COM" in out)
    run_keys(m, "ERA TESTSAVE.COM\r")
    disks.save_drive(m.drives[0])
    out = run_keys(m, "DIR\r")
    t.true("ERA removed file", b"TESTSAVE" not in out)


def test_cpmfs(t):
    import subprocess
    tmp = tempfile.mkdtemp()
    img = os.path.join(tmp, "c.img")
    disks.format_image(img, disks.HARDDISK)
    data = bytes((i * 7 + 3) & 0xFF for i in range(4096))
    src = os.path.join(tmp, "src.bin")
    with open(src, "wb") as f:
        f.write(data)
    r = subprocess.run([sys.executable, "tools/cpmfs.py", img, "put",
                        "BIGFILE.BIN", src])
    t.eq("cpmfs put rc", r.returncode, 0)
    dst = os.path.join(tmp, "dst.bin")
    r = subprocess.run([sys.executable, "tools/cpmfs.py", img, "get",
                        "BIGFILE.BIN", dst])
    t.eq("cpmfs get rc", r.returncode, 0)
    with open(dst, "rb") as f:
        t.eq("cpmfs roundtrip", f.read(), data)


def test_banking(t):
    tmp = tempfile.mkdtemp()
    m, _ = fresh_machine(tmp, bnktest=True)
    m.run(steps=300_000)
    out = run_keys(m, "BNKTEST\r")
    t.true("bnkcpy/bnkcpyr roundtrip", b"COPY OK" in out)
    t.true("bnkcal into bank 1", b"CALL OK" in out)


CC80_PROGRAMS = {
    # source -> (name, expected console fragment, extra keys or None)
    "hello.c":   ("HELLO", b"Hello, CP/M world!", None),
    "arrays.c":  ("ARRAYS", b"150", None),
    "while.c":   ("WHILE", b"0 1 2 3 4 5 6 7 8 9", None),
    "localarr.c": ("LOCARR", b"45", None),
    "nested.c":  ("NESTED", b"4681012141618", None),
    "ifzero.c":  ("IFZERO", b"OK", None),
    "cmp.c":     ("CMP", b"A\nB\nC\nD\nE\nF\nG\nH\nI\nJ\nK\nL\nM\nN", None),
    "sieve.c":   ("SIEVE", b"25", None),
    "demo.c":    ("DEMO", b"2 3 5 7 11 13 17 19 23 29", None),
    "echo.c":    ("ECHO", b"HH", "HI\rX\r"),
}


def test_cc80(t):
    """Compile tests/cc80/*.c with cc80, assemble, run under real CCP."""
    import subprocess
    import tools.cc80 as cc80
    from tools.asm80 import Assembler
    tmp = tempfile.mkdtemp()
    for src_name, (name, want, keys) in sorted(CC80_PROGRAMS.items()):
        src = os.path.join("tests", "cc80", src_name)
        with open(src) as f:
            asm_text = cc80.compile_source(f.read())
        asm_path = os.path.join(tmp, src_name + ".asm")
        with open(asm_path, "w") as f:
            f.write(asm_text)
        a = Assembler()
        a.assemble(asm_path, 0x0100)
        com = bytearray()
        for _start, data in a.segments:
            com += data
        com_path = os.path.join(tmp, name + ".COM")
        with open(com_path, "wb") as f:
            f.write(com)
        img_a = os.path.join(tmp, name.lower() + ".img")
        disks.format_image(img_a, disks.FLOPPY)
        r = subprocess.run([sys.executable, "tools/cpmfs.py", img_a,
                            "put", name + ".COM", com_path])
        t.eq("cc80 %s cpmfs rc" % src_name, r.returncode, 0)
        with open("assets/cpm_sys.bin", "rb") as f:
            sysimg = f.read()
        m = make_machine(sysimg, bios_base=0xF600,
                         disk_a=disks.load_drive(img_a, disks.FLOPPY))
        m.boot(0xF600)
        m.run(steps=400_000)
        out = run_keys(m, name + "\r" + (keys or ""), budget=8_000_000)
        t.true("cc80 %s output" % src_name, want in out)
        t.true("cc80 %s warm boot" % src_name,
               out.endswith(b"A>") or out.endswith(b"\r\nA>"))


def test_cc80cpm(t):
    """CC80.COM: CP/M-resident C compiler battery (bare-8080 harness)."""
    sys.path.insert(0, HERE)
    from cc80cpm_bare import (build_cc80_com, compile_program, run_program,
                              PROGRAMS)
    img = build_cc80_com()
    for name, (want, keys) in sorted(PROGRAMS.items()):
        src = os.path.join("tests", "cc80", name + ".c")
        with open(src, "rb") as f:
            source = f.read()
        com = compile_program(img, name + ".c", source)
        t.true("cc80cpm %s compiled" % name, len(com) > 0)
        out = run_program(com, keys)
        t.eq("cc80cpm %s output" % name, out, want)


def test_basic(t):
    """BAS80.COM: CP/M-resident BASIC interpreter battery."""
    sys.path.insert(0, HERE)
    import basic_bare
    for name, keys, want in basic_bare.CASES:
        out, _ = basic_bare.run_basic(keys, max_steps=3_000_000)
        t.true("basic %s output" % name, want in out)


def test_pascal(t):
    """PAS80.COM: CP/M-resident Pascal compiler battery."""
    sys.path.insert(0, HERE)
    from pascalcpm_bare import (build_pas80_com, compile_program, run_program,
                                PROGRAMS)
    img = build_pas80_com()
    for name, (want, keys) in sorted(PROGRAMS.items()):
        src = os.path.join("tests", "pascal", name + ".pas")
        with open(src, "rb") as f:
            source = f.read()
        com = compile_program(img, name.upper()[:8] + ".PAS", source)
        t.true("pascal %s compiled" % name, len(com) > 0)
        out = run_program(com, keys)
        t.eq("pascal %s output" % name, out, want)


def test_nano(t):
    """NANO80.COM: CP/M-resident editor battery (bare-8080 harness)."""
    sys.path.insert(0, HERE)
    import unittest
    import nanocpm_bare
    suite = unittest.TestLoader().loadTestsFromModule(nanocpm_bare)
    result = unittest.TextTestRunner(verbosity=0).run(suite)
    t.true("nano80 battery", result.wasSuccessful())
    for f, _ in result.failures + result.errors:
        FAIL.append("nano80: %s" % f)


def test_vi(t):
    """VI80.COM: CP/M-resident vi-flavoured editor battery (bare-8080)."""
    sys.path.insert(0, HERE)
    import unittest
    import vi_bare
    suite = unittest.TestLoader().loadTestsFromModule(vi_bare)
    result = unittest.TextTestRunner(verbosity=0).run(suite)
    t.true("vi80 battery", result.wasSuccessful())
    for f, _ in result.failures + result.errors:
        FAIL.append("vi80: %s" % f)


def test_advent(t):
    """ADVENT80.COM: CP/M-resident Colossal Cave battery (bare-8080)."""
    sys.path.insert(0, HERE)
    import unittest
    import advent_bare
    suite = unittest.TestLoader().loadTestsFromModule(advent_bare)
    result = unittest.TextTestRunner(verbosity=0).run(suite)
    t.true("advent80 battery", result.wasSuccessful())
    for f, _ in result.failures + result.errors:
        FAIL.append("advent80: %s" % f)


def test_tet(t):
    """TET80.COM: CP/M-resident Tetris battery (bare-8080)."""
    sys.path.insert(0, HERE)
    import unittest
    import tet_bare
    suite = unittest.TestLoader().loadTestsFromModule(tet_bare)
    result = unittest.TextTestRunner(verbosity=0).run(suite)
    t.true("tet80 battery", result.wasSuccessful())
    for f, _ in result.failures + result.errors:
        FAIL.append("tet80: %s" % f)


def test_rog(t):
    """ROG80.COM: CP/M-resident Rogue battery (bare-8080)."""
    sys.path.insert(0, HERE)
    import unittest
    import rogue_bare
    suite = unittest.TestLoader().loadTestsFromModule(rogue_bare)
    result = unittest.TextTestRunner(verbosity=0).run(suite)
    t.true("rog80 battery", result.wasSuccessful())
    for f, _ in result.failures + result.errors:
        FAIL.append("rog80: %s" % f)


def test_forth(t):
    sys.path.insert(0, HERE)
    from forth_bare import ForthHarness, BATTERY
    h = ForthHarness()
    t.eq("forth banner", bytes(h.out), b"SYNTON 80 CP/M 2.2\r\n")
    for src, want in BATTERY:
        t.eq("forth %r" % src, h.feed(src), want)
    h.feed(b"BYE")
    t.true("forth BYE warm boot", h.halted)


def main():
    print("building system image ...")
    build_mod.build(verbose=False)
    suites = [v for k, v in sorted(globals().items())
              if k.startswith("test_") and callable(v)]
    t = T()
    for s in suites:
        print("== %s" % s.__name__)
        s(t)
    print("\n%d passed, %d failed" % (len(PASS), len(FAIL)))
    for f in FAIL:
        print("FAIL:", f)
    return 1 if FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())