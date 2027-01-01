# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""i8080 — from-scratch Intel 8080 core for CPM_Workstation.

State: A, B, C, D, E, H, L, SP, PC, flags (Z S P CY AC).
Undefined opcodes (08,10,18,20,28,30,38,CB,D9,DD,ED,FD) count as faults
but execute as NOP so stray execution is observable, not fatal.
"""
import sys

Z = 0x02
S = 0x80
P = 0x04
CY = 0x01
AC = 0x10


class MachineError(Exception):
    pass


class I8080:
    def __init__(self, bus):
        self.bus = bus          # provides read_mem, write_mem, port_in, port_out
        self.a = self.b = self.c = self.d = self.e = self.h = self.l = 0
        self.sp = 0
        self.pc = 0
        self.zf = self.sf = self.pf = self.cy = self.ac = 0
        self.ien = 1
        self.halted = False
        self.fault_count = 0

    # ---------------------------------------------------------- helpers
    @property
    def bc(self):
        return (self.b << 8) | self.c

    @bc.setter
    def bc(self, v):
        self.b, self.c = (v >> 8) & 0xFF, v & 0xFF

    @property
    def de(self):
        return (self.d << 8) | self.e

    @de.setter
    def de(self, v):
        self.d, self.e = (v >> 8) & 0xFF, v & 0xFF

    @property
    def hl(self):
        return (self.h << 8) | self.l

    @hl.setter
    def hl(self, v):
        self.h, self.l = (v >> 8) & 0xFF, v & 0xFF

    def rd(self, addr):
        return self.bus.read_mem(addr)

    def wr(self, addr, val):
        self.bus.write_mem(addr, val)

    def fetch(self):
        v = self.rd(self.pc)
        self.pc = (self.pc + 1) & 0xFFFF
        return v

    def fetch16(self):
        lo = self.fetch()
        hi = self.fetch()
        return (hi << 8) | lo

    def push16(self, v):
        self.sp = (self.sp - 2) & 0xFFFF
        self.wr(self.sp, v & 0xFF)
        self.wr((self.sp + 1) & 0xFFFF, (v >> 8) & 0xFF)

    def pop16(self):
        hi = self.rd((self.sp + 1) & 0xFFFF)
        lo = self.rd(self.sp)
        self.sp = (self.sp + 2) & 0xFFFF
        return (hi << 8) | lo

    # ----------------------------------------------------------- flags
    def _set_zsp(self, v):
        v &= 0xFF
        self.zf = 1 if v == 0 else 0
        self.sf = (v >> 7) & 1
        self.pf = 1 if bin(v).count("1") % 2 == 0 else 0
        return v

    def _parity_table(self):
        t = []
        for v in range(256):
            t.append(1 if bin(v).count("1") % 2 == 0 else 0)
        return t

    # ------------------------------------------------------------ ALU
    def _add(self, val, carry_in=0):
        base = self.a + val + carry_in
        r = base & 0xFF
        self.ac = 1 if ((self.a & 0x0F) + (val & 0x0F) + carry_in) > 0x0F else 0
        self.cy = 1 if base > 0xFF else 0
        self._set_zsp(r)
        self.a = r

    def _sub(self, val, borrow_in=0):
        base = self.a - val - borrow_in
        r = base & 0xFF
        self.ac = 1 if ((self.a & 0x0F) - (val & 0x0F) - borrow_in) < 0 else 0
        self.cy = 1 if base < 0 else 0
        self._set_zsp(r)
        self.a = r
        return r

    def _ana(self, val):
        self.ac = 1 if ((self.a | val) & 0x08) else 0
        self.a = self._set_zsp(self.a & val)
        self.cy = 0

    def _xra(self, val):
        self.a = self._set_zsp(self.a ^ val)
        self.cy = self.ac = 0

    def _ora(self, val):
        self.a = self._set_zsp(self.a | val)
        self.cy = self.ac = 0

    def _cmp(self, val):
        a = self.a
        self._sub(val)
        self.a = a            # CMP must not alter the accumulator

    def _dad(self, val):
        r = self.hl + val
        self.cy = 1 if r > 0xFFFF else 0
        self.hl = r & 0xFFFF

    def _daa(self):
        # Intel 8080 manual, sequential: adjust the low nibble first,
        # then test the *updated* high nibble.
        cy = self.cy
        if (self.a & 0x0F) > 9 or self.ac:
            self.ac = 1
            if self.a + 0x06 > 0xFF:
                cy = 1
            a = self.a + 0x06
        else:
            self.ac = 0
            a = self.a
        if (a >> 4) > 9 or self.cy:
            a += 0x60
            cy = 1
        r = a & 0xFF
        self.cy = cy
        self._set_zsp(r)
        self.a = r

    # Real 8080 flag byte: S=bit7, Z=bit6, 0=bit5, AC=bit4, 0=bit3,
    # P=bit2, 1=bit1 (always), CY=bit0.
    def flags_byte(self):
        f = 0x02                    # bit 1 always set on the 8080
        f |= 0x40 if self.zf else 0
        f |= 0x10 if self.ac else 0
        f |= 0x04 if self.pf else 0
        f |= 0x80 if self.sf else 0
        f |= 0x01 if self.cy else 0
        return f

    def set_flags_byte(self, f):
        self.zf = 1 if f & 0x40 else 0
        self.ac = 1 if f & 0x10 else 0
        self.pf = 1 if f & 0x04 else 0
        self.sf = 1 if f & 0x80 else 0
        self.cy = 1 if f & 0x01 else 0

    def _cond(self, code):
        return [self.zf == 0, self.zf == 1, self.cy == 0, self.cy == 1,
                self.pf == 0, self.pf == 1, self.sf == 0, self.sf == 1][code]

    # ---------------------------------------------------------- memory
    _REG_NAMES = "bcdehlm? a"

    def _reg_read(self, code):
        if code == 6:
            return self.rd(self.hl)
        return (self.b, self.c, self.d, self.e, self.h, self.l, None, self.a)[code]

    def _reg_write(self, code, val):
        val &= 0xFF
        if code == 6:
            self.wr(self.hl, val)
        elif code == 7:
            self.a = val
        else:
            regs = [self.b, self.c, self.d, self.e, self.h, self.l]
            regs[code] = val
            self.b, self.c, self.d, self.e, self.h, self.l = regs

    # ------------------------------------------------------- execution
    def step(self):
        """Execute one instruction; a halted CPU executes nothing and
        consumes no cycles until interrupt()/reset clears `halted`."""
        if self.halted:
            return 0
        op = self.fetch()
        return self.execute(op)

    def interrupt(self, opcode):
        """Drive one instruction onto the bus as an interrupt (RST or
        any opcode). Honors ien; clears `halted` like real silicon."""
        if not self.ien:
            return 0
        self.halted = False
        return self.execute(opcode)

    def execute(self, op):
        hi = op >> 3
        lo3 = op & 7

        # 1-byte NOPs / undefined
        if op in (0x00, 0x08, 0x10, 0x18, 0x20, 0x28, 0x30, 0x38, 0xCB,
                  0xD9, 0xDD, 0xED, 0xFD):
            if op != 0x00:
                self.fault_count += 1
            return 4

        # mov r,r
        if 0x40 <= op <= 0x7F:
            if op == 0x76:
                # HLT halts the processor but leaves the interrupt
                # flip-flops alone (only EI/DI change ien).
                self.halted = True
                return 7
            src = op & 7
            dst = (op >> 3) & 7
            self._reg_write(dst, self._reg_read(src))
            return 5

        # add-group src
        if 0x80 <= op <= 0xBF:
            val = self._reg_read(lo3)
            fn = (op >> 3) & 7
            [self._add, lambda v: self._add(v, self.cy), self._sub,
             lambda v: self._sub(v, self.cy), self._ana, self._xra,
             self._ora, self._cmp][fn](val)
            return 4 if lo3 != 6 else 7

        # immediate ALU 0xC6/CE/D6/DE/E6/EE/F6/FE
        if op in (0xC6, 0xCE, 0xD6, 0xDE, 0xE6, 0xEE, 0xF6, 0xFE):
            val = self.fetch()
            {0xC6: self._add, 0xCE: lambda v: self._add(v, self.cy),
             0xD6: self._sub, 0xDE: lambda v: self._sub(v, self.cy),
             0xE6: self._ana, 0xEE: self._xra, 0xF6: self._ora,
             0xFE: self._cmp}[op](val)
            return 7

        # mvi
        if op in (0x06, 0x0E, 0x16, 0x1E, 0x26, 0x2E, 0x36, 0x3E):
            val = self.fetch()
            self._reg_write(hi, val)
            return 7 if hi != 6 else 10

        # lxi
        if op in (0x01, 0x11, 0x21, 0x31):
            v = self.fetch16()
            if op == 0x01:
                self.bc = v
            elif op == 0x11:
                self.de = v
            elif op == 0x21:
                self.hl = v
            else:
                self.sp = v
            return 10

        # inx / dcx
        if op in (0x03, 0x13, 0x23, 0x33):
            if op == 0x03:
                self.bc = (self.bc + 1) & 0xFFFF
            elif op == 0x13:
                self.de = (self.de + 1) & 0xFFFF
            elif op == 0x23:
                self.hl = (self.hl + 1) & 0xFFFF
            else:
                self.sp = (self.sp + 1) & 0xFFFF
            return 5
        if op in (0x0B, 0x1B, 0x2B, 0x3B):
            if op == 0x0B:
                self.bc = (self.bc - 1) & 0xFFFF
            elif op == 0x1B:
                self.de = (self.de - 1) & 0xFFFF
            elif op == 0x2B:
                self.hl = (self.hl - 1) & 0xFFFF
            else:
                self.sp = (self.sp - 1) & 0xFFFF
            return 5

        # inr / dcr
        if op in (0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C):
            v = self._reg_read(hi)
            self.ac = 1 if (v & 0x0F) == 0x0F else 0
            v = (v + 1) & 0xFF
            self._set_zsp(v)
            self._reg_write(hi, v)
            return 5 if hi != 6 else 10
        if op in (0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D):
            v = self._reg_read(hi)
            self.ac = 1 if (v & 0x0F) == 0 else 0
            v = (v - 1) & 0xFF
            self._set_zsp(v)
            self._reg_write(hi, v)
            return 5 if hi != 6 else 10

        # dad
        if op in (0x09, 0x19, 0x29, 0x39):
            self._dad({0x09: self.bc, 0x19: self.de, 0x29: self.hl,
                       0x39: self.sp}[op])
            return 10

        # stax / ldax
        if op in (0x02, 0x12):
            self.wr({0x02: self.bc, 0x12: self.de}[op], self.a)
            return 7
        if op in (0x0A, 0x1A):
            self.a = self.rd({0x0A: self.bc, 0x1A: self.de}[op])
            return 7

        # direct
        if op == 0x32:
            addr = self.fetch16()
            self.wr(addr, self.a)
            return 13
        if op == 0x3A:
            addr = self.fetch16()
            self.a = self.rd(addr)
            return 13
        if op == 0x22:
            addr = self.fetch16()
            self.wr(addr, self.l)
            self.wr((addr + 1) & 0xFFFF, self.h)
            return 16
        if op == 0x2A:
            addr = self.fetch16()
            self.l = self.rd(addr)
            self.h = self.rd((addr + 1) & 0xFFFF)
            return 16

        # stack
        if op in (0xC5, 0xD5, 0xE5, 0xF5):
            val = {0xC5: self.bc, 0xD5: self.de, 0xE5: self.hl,
                   0xF5: (self.a << 8) | self.flags_byte()}[op]
            self.push16(val)
            return 11
        if op in (0xC1, 0xD1, 0xE1, 0xF1):
            v = self.pop16()
            if op == 0xC1:
                self.bc = v
            elif op == 0xD1:
                self.de = v
            elif op == 0xE1:
                self.hl = v
            else:
                self.a = (v >> 8) & 0xFF
                self.set_flags_byte(v & 0xFF)
            return 10
        if op == 0xE3:  # xthl
            lo = self.rd(self.sp)
            hi_b = self.rd((self.sp + 1) & 0xFFFF)
            self.wr(self.sp, self.l)
            self.wr((self.sp + 1) & 0xFFFF, self.h)
            self.l, self.h = lo, hi_b
            return 18
        if op == 0xF9:  # sphl
            self.sp = self.hl
            return 5
        if op == 0xE9:  # pchl
            self.pc = self.hl
            return 5

        # jumps / calls / rets
        if op == 0xC3:
            self.pc = self.fetch16()
            return 10
        if op in (0xC2, 0xCA, 0xD2, 0xDA, 0xE2, 0xEA, 0xF2, 0xFA):
            addr = self.fetch16()
            if self._cond(((op - 0xC2) & 0x38) >> 3):
                self.pc = addr
            return 10
        if op == 0xCD:
            addr = self.fetch16()
            self.push16(self.pc)
            self.pc = addr
            return 17
        if op in (0xC4, 0xCC, 0xD4, 0xDC, 0xE4, 0xEC, 0xF4, 0xFC):
            addr = self.fetch16()
            if self._cond(((op - 0xC4) & 0x38) >> 3):
                self.push16(self.pc)
                self.pc = addr
                return 17          # taken: full call
            return 11               # not taken: fetch+discard only
        if op == 0xC9:
            self.pc = self.pop16()
            return 10
        if op in (0xC0, 0xC8, 0xD0, 0xD8, 0xE0, 0xE8, 0xF0, 0xF8):
            if self._cond(((op - 0xC0) & 0x38) >> 3):
                self.pc = self.pop16()
                return 11          # taken: pop + jump
            return 5                # not taken
        if op == 0xE9:  # unreachable (pchl above); keep for safety
            self.pc = self.hl
            return 5
        # rst
        if (op & 0xC7) == 0xC7:
            self.push16(self.pc)
            self.pc = op & 0x38
            return 11

        # io / control
        if op == 0xDB:
            port = self.fetch()
            self.a = self.bus.port_in(port) & 0xFF
            return 10
        if op == 0xD3:
            port = self.fetch()
            self.bus.port_out(port, self.a)
            return 10
        if op == 0xF3:
            self.ien = 0
            return 4
        if op == 0xFB:
            self.ien = 1
            return 4

        # rotates
        if op == 0x07:  # rlc
            c = (self.a >> 7) & 1
            self.a = ((self.a << 1) & 0xFF) | c
            self.cy = c
            return 4
        if op == 0x0F:  # rrc
            c = self.a & 1
            self.a = (self.a >> 1) | (c << 7)
            self.cy = c
            return 4
        if op == 0x17:  # ral
            c = (self.a >> 7) & 1
            self.a = ((self.a << 1) & 0xFF) | self.cy
            self.cy = c
            return 4
        if op == 0x1F:  # rar
            c = self.a & 1
            self.a = (self.a >> 1) | (self.cy << 7)
            self.cy = c
            return 4
        if op == 0x27:  # daa
            self._daa()
            return 4
        if op == 0x2F:  # cma
            self.a ^= 0xFF
            return 4
        if op == 0x37:  # stc
            self.cy = 1
            return 4
        if op == 0x3F:  # cmc
            self.cy = 0 if self.cy else 1
            return 4

        if op in (0xEB,):  # xchg
            t = self.h
            self.h = self.d
            self.d = t
            t = self.l
            self.l = self.e
            self.e = t
            return 4
        if op == 0xF9:  # sphl
            self.sp = self.hl
            return 5

        raise MachineError("unimplemented opcode 0x%02X at 0x%04X" % (op, (self.pc - 1) & 0xFFFF))


    def run(self, steps):
        total = 0
        for _ in range(steps):
            if self.halted:
                break
            total += self.step()
        return total