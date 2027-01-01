# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""machine — the CPM_Workstation virtual machine.

128K RAM (two 64K banks, latch at port F0h), 8080 CPU, console ports,
disk ports, bank trampoline copy on cold boot, clean-stop port FFh.
"""
from .i8080 import I8080, MachineError
from .console import Console
from . import disks as dk

CONSTAT, CONIN, CONOUT = 0xE0, 0xE1, 0xE2
LSTAT, LSTOUT = 0xE4, 0xE5
BANKPORT = 0xF0
STOPPORT = 0xFF

# standard memory map (docs/02-spec.md)
CCP_BASE = 0xE000
BDOS_BASE = 0xE800
TPA_TOP = CCP_BASE


class Memory:
    """Two 64K banks; bank latch swaps the whole address space."""

    def __init__(self):
        self.banks = [bytearray(0x10000) for _ in range(2)]
        self.bank = 0

    def _cur(self):
        return self.banks[self.bank]

    def read_mem(self, addr):
        return self._cur()[addr & 0xFFFF]

    def write_mem(self, addr, val):
        self._cur()[addr & 0xFFFF] = val & 0xFF

    def load(self, addr, data, bank=0):
        self.banks[bank][addr:addr + len(data)] = data

    def set_bank(self, b):
        if b not in (0, 1):
            raise MachineError("bad bank %d" % b)
        self.bank = b

    def snapshot(self):
        return bytes(self._cur())


class Machine:
    def __init__(self, system_image=None, drives=None, keyboard=None):
        """system_image: bytes for 0xE000..0xFFFF of bank 0 (CCP/BDOS/BIOS).
        drives: dict drive-number -> DiskDrive (0,1 floppy; 2 hard disk)."""
        self.mem = Memory()
        self.console = Console()
        self.cpu = I8080(self)
        self.drives = drives or {}
        self.bios_base = None
        self.stopped = False
        self.steps = 0
        self.list_out = None           # optional capture list for LST port
        if system_image:
            self.install_system(system_image)

    # ------------------------------------------------------------- boot
    def install_system(self, image):
        self.mem.load(CCP_BASE, image)
        # transient page-0 placeholder until the BIOS boot sets it properly
        self.mem.load(0x0000, b"\xC3\x00\x00")

    def boot(self, bios_base=None):
        if bios_base:
            self.bios_base = bios_base
        self.mem.set_bank(0)
        self.stopped = False
        # copy trampoline page FF00-FFFF into bank 1
        tramp = bytes(self.mem.banks[0][0xFF00:0x10000])
        self.mem.banks[1][0xFF00:0x10000] = tramp
        self.cpu.pc = self.bios_base          # BIOS entry 0: cold boot
        self.cpu.sp = CCP_BASE
        self.cpu.halted = False

    # ------------------------------------------------------------ memory (bus iface)
    def read_mem(self, addr):
        return self.mem.read_mem(addr)

    def write_mem(self, addr, val):
        self.mem.write_mem(addr, val)

    # ------------------------------------------------------------ ports
    def port_in(self, port):
        if port == CONSTAT:
            return 0xFF if self.console.key_pending() else 0x00
        if port == CONIN:
            return self.console.key_read()
        if port == LSTAT:
            return 0xFF
        if port == BANKPORT:
            return self.mem.bank
        if port == 0xF1:
            return 0xC1                        # machine ID [TBD formalise]
        if 0xD0 <= port <= 0xD6 and self.drives:
            cur = self.current_drive()
            if cur is not None:
                return cur.port_read(port)
        return 0x00

    def port_out(self, port, val):
        if port == CONOUT:
            self.console.conout(val)
        elif port == LSTOUT:
            if self.list_out is not None:
                self.list_out.append(val)
        elif port == BANKPORT:
            if val in (0, 1):
                self.mem.set_bank(val)
        elif port == 0xF2:                     # bank TOGGLE (any value)
            self.mem.set_bank(1 - self.mem.bank)
        elif port == STOPPORT and val == 0:
            self.stopped = True
        elif 0xD0 <= port <= 0xD3 or port == 0xD4:
            if port == 0xD0:
                self.cur_sel = val & 0x0F
            cur = self.current_drive()
            if cur is not None:
                cur.port_write(port, val)
        elif port == 0xD6:
            cur = self.current_drive()
            if cur is not None:
                cur.data_write_byte(val)

    def current_drive(self):
        return self.drives.get(getattr(self, "cur_sel", 0))

    # ------------------------------------------------------------ run
    def step(self, n=1):
        for _ in range(n):
            if self.stopped or self.cpu.halted:
                return
            self.cpu.step()
            self.steps += 1

    def run(self, steps=1_000_000, until_prompt=None):
        """Run up to `steps`; if until_prompt (bytes str) appears in the
        console capture, stop and return True."""
        self.console.capture_on = True
        try:
            for _ in range(steps):
                if self.stopped or self.cpu.halted:
                    break
                self.cpu.step()
                self.steps += 1
                if until_prompt is not None and _contains_tail(
                        self.console.capture, until_prompt):
                    return True
            return False
        finally:
            self.console.capture_on = False

    def type_keys(self, s):
        self.console.type_keys(s)


def _contains_tail(capture, seq):
    if len(capture) < len(seq):
        return False
    tail = capture[-len(seq):]
    return bytes(tail) == seq


def make_machine(system_image, disk_a=None, disk_b=None, disk_c=None,
                 bios_base=None):
    drives = {}
    if disk_a is not None:
        drives[0] = disk_a
    if disk_b is not None:
        drives[1] = disk_b
    if disk_c is not None:
        drives[2] = disk_c
    m = Machine(system_image, drives)
    if bios_base is None:
        raise ValueError("bios_base required (from tools/build.py info)")
    m.boot(bios_base)
    return m