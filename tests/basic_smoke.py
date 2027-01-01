#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""Smoke test driver for BAS80: one tiny scenario with step budget + pc dump."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
from cpmw.i8080 import I8080
from tools.asm80 import Assembler

BDOS_RET = 0xF000
DMA_DEFAULT = 0x0080

class FlatBus:
    def __init__(self):
        self.mem = bytearray(0x10000)
        self.out = bytearray()
        self.keys = []
        self.files = {}
        self._dma = DMA_DEFAULT
    def read_mem(self, p): return self.mem[p & 0xFFFF]
    def write_mem(self, p, v): self.mem[p & 0xFFFF] = v & 0xFF
    def port_in(self, p): return 0
    def port_out(self, p, v): pass
    def poke(self, start, data):
        for i, v in enumerate(data):
            self.mem[(start + i) & 0xFFFF] = v & 0xFF
    def fcb_name(self, fcb):
        raw = bytes(self.mem[(fcb + i) & 0xFFFF] & 0x7F for i in range(1, 12))
        name = raw[0:8].decode("latin-1").rstrip()
        ext = raw[8:11].decode("latin-1").rstrip()
        return name + ("." + ext if ext else "")

class BDOS:
    def __init__(self, bus): self.bus = bus
    def call(self, cpu):
        fn = cpu.c; bus = self.bus
        if fn == 1:
            cpu.a = bus.keys.pop(0) if bus.keys else 0x1A
        elif fn == 2:
            bus.out.append(cpu.e)
        elif fn == 15:
            fcb = cpu.de
            name = bus.fcb_name(fcb)
            for f in bus.files.values():
                if f["name"].upper() == name.upper():
                    bus.files[fcb] = {"data": f["data"], "pos": 0, "name": name}
                    cpu.a = 0
                    return
            cpu.a = 0xFF
        elif fn == 16:
            cpu.a = 0
        elif fn == 20:
            fcb = cpu.de
            f = bus.files.get(fcb)
            if f is None or f["pos"] >= len(f["data"]):
                bus.poke(bus._dma, bytes(128)); cpu.a = 1
            else:
                chunk = f["data"][f["pos"]:f["pos"] + 128]
                bus.poke(bus._dma, chunk + bytes(128 - len(chunk)))
                f["pos"] += 128
                cpu.a = 0
        elif fn == 21:
            fcb = cpu.de
            f = bus.files.get(fcb)
            if f is None:
                f = {"data": bytearray(), "pos": 0, "name": bus.fcb_name(fcb)}
                bus.files[fcb] = f
            f["data"] += bytes(bus.mem[bus._dma:bus._dma + 128])
            cpu.a = 0
        elif fn == 22:
            fcb = cpu.de
            bus.files[fcb] = {"data": bytearray(), "pos": 0, "name": bus.fcb_name(fcb)}
            cpu.a = 0
        elif fn == 26:
            bus._dma = cpu.de
        else:
            cpu.a = 0xFF

def build_basic_com():
    asm = Assembler()
    asm.assemble(os.path.join(ROOT, "tools", "basiccpm.asm"), 0x0100)
    lo, flat = asm.flat()
    return flat

def run_basic(keys, max_steps=400_000):
    img = build_basic_com()
    bus = FlatBus()
    bus.poke(0x0005, bytes([0xC3, BDOS_RET & 0xFF, BDOS_RET >> 8]))
    bus.poke(BDOS_RET, b"\xC9")
    bus.poke(0x0100, img)
    cpu = I8080(bus)
    cpu.sp = 0xFF00
    cpu.pc = 0x0100
    bus.keys = list(keys)
    bdos = BDOS(bus)
    cpu.halted = False
    steps = 0
    trace = []
    while True:
        if cpu.pc == BDOS_RET:
            bdos.call(cpu); cpu.step(); continue
        if cpu.halted or cpu.pc == 0:
            return bytes(bus.out), None
        trace.append(cpu.pc)
        if len(trace) > 48: trace.pop(0)
        cpu.step()
        steps += 1
        if steps > max_steps:
            return bytes(bus.out), trace

if __name__ == "__main__":
    keys = (sys.argv[1] if len(sys.argv) > 1 else "SYSTEM\r").encode()
    out, trace = run_basic(keys)
    print("OUT:", out)
    if trace is not None:
        print("RUNAWAY, last pcs:", " ".join(hex(p) for p in trace))
    else:
        print("terminated cleanly")
