#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""asm80  a two-pass 8080 cross-assembler (AS-syntax subset).

Assembles the Lineo-licensed Digital Research CP/M 2.2 sources
(ccp.asm, bdos.asm, reformatted by Eric Smith for Macro Assembler AS)
plus our own BIOS, without needing Macro Assembler AS.

Supported syntax (verified against a census of ccp.asm/bdos.asm):
  label:  opcode operands   ; comment        (fields tab/space separated)
  label   equ  expr
  org expr / ifdef SYM / ifndef SYM / if expr / else / endif / end
  db <expr|expr-list|"string">  / dw expr-list / ds byte|word|expr
  .cpu 8080 / title "..." ignored
  expressions: + - * / & | ~ ( ) , $ , hex (0FFh), binary (0101b),
  octal (123o), decimal, 'c' character constants; unary minus.
"""
import re
import sys

REGS = {"b": 0, "c": 1, "d": 2, "e": 3, "h": 4, "l": 5, "m": 6, "a": 7}
RP_LXI = {"b": 0, "d": 1, "h": 2, "sp": 3, "bc": 0, "de": 1, "hl": 2}
RP_PUSH = {"b": 0, "d": 1, "h": 2, "psw": 3}

ONE_BYTE = {
    "nop": 0x00, "rlc": 0x07, "rrc": 0x0F, "ral": 0x17, "rar": 0x1F,
    "daa": 0x27, "cma": 0x2F, "stc": 0x37, "cmc": 0x3F, "ret": 0xC9,
    "xchg": 0xEB, "xthl": 0xE3, "pchl": 0xE9, "sphl": 0xF9, "hlt": 0x76,
    "di": 0xF3, "ei": 0xFB,
    "rm": 0xF8, "rpo": 0xE0, "rpe": 0xE8, "rp": 0xF0,
    "rnz": 0xC0, "rz": 0xC8, "rnc": 0xD0, "rc": 0xD8,
}
DAD = {"b": 0x09, "d": 0x19, "h": 0x29, "sp": 0x39}
INX = {"b": 0x03, "d": 0x13, "h": 0x23, "sp": 0x33}
DCX = {"b": 0x0B, "d": 0x1B, "h": 0x2B, "sp": 0x3B}
STAX = {"b": 0x02, "d": 0x12}
LDAX = {"b": 0x0A, "d": 0x1A}
PUSH = {"b": 0xC5, "d": 0xD5, "h": 0xE5, "psw": 0xF5}
POP = {"b": 0xC1, "d": 0xD1, "h": 0xE1, "psw": 0xF1}
INR = {r: 0x04 + 8 * v for r, v in REGS.items()}
DCR = {r: 0x05 + 8 * v for r, v in REGS.items()}

CC = {"nz": 0x00, "z": 0x08, "nc": 0x10, "c": 0x18, "po": 0x20, "pe": 0x28, "p": 0x30, "m": 0x38}
ALU_SRC = {"add": 0x80, "adc": 0x88, "sub": 0x90, "sbb": 0x98, "ana": 0xA0, "xra": 0xA8, "ora": 0xB0, "cmp": 0xB8}
ALU_IMM = {"adi": 0xC6, "aci": 0xCE, "sui": 0xD6, "sbi": 0xDE, "ani": 0xE6, "xri": 0xEE, "ori": 0xF6, "cpi": 0xFE}
ADDR_OP = {"lda": 0x3A, "sta": 0x32, "lhld": 0x2A, "shld": 0x22, "jmp": 0xC3, "call": 0xCD}
JCC = {"jnz": 0xC2, "jz": 0xCA, "jnc": 0xD2, "jc": 0xDA, "jpo": 0xE2, "jpe": 0xEA, "jp": 0xF2, "jm": 0xFA}
CCC = {"cnz": 0xC4, "cz": 0xCC, "cnc": 0xD4, "cc": 0xDC, "cpo": 0xE4, "cpe": 0xEC, "cp": 0xF4, "cm": 0xFC}

DIRECTIVES = {"equ", "set", "org", "db", "dw", "ds", "if", "ifdef", "ifndef", "else",
              "endif", "end", "cpu", "title", "page", "public", "extrn", "list", "nolist"}

OPCODES = set(ONE_BYTE) | set(ALU_SRC) | set(ALU_IMM) | set(ADDR_OP) | set(JCC) | set(CCC) \
    | {"mov", "mvi", "lxi", "rst", "in", "out", "dad", "inx", "dcx", "stax", "ldax",
    "push", "pop", "inr", "dcr"}


class AsmError(Exception):
    pass


def strip_comment(line):
    out = []
    i, n = 0, len(line)
    in_str = False
    while i < n:
        ch = line[i]
        if ch == '"':
            in_str = not in_str
            out.append(ch)
            i += 1
            continue
        if ch == "'" and not in_str and i + 2 < n and line[i + 2] == "'":
            out.append(line[i:i + 3])
            i += 3
            continue
        if ch == ";" and not in_str:
            break
        out.append(ch)
        i += 1
    return "".join(out)


TOKEN_RE = re.compile(
    r'\s*(?:(?P<num>[0-9][0-9a-fA-F]*[hHbBoOdD]?)'
    r'|(?P<sym>[A-Za-z_.][A-Za-z0-9_.]*\$?)'
    r'|(?P<char>\'(?:[^\'\\]|\\.)\')'
    r'|(?P<str>"(?:[^"])*")'
    r'|(?P<op>[-+*/&|~()<>,$]))')


def tokenize_expr(s):
    toks = []
    i = 0
    while i < len(s):
        if s[i].isspace():
            i += 1
            continue
        m = TOKEN_RE.match(s, i)
        if not m or m.end() == i:
            raise AsmError("bad expression near %r" % s[i:i + 12])
        i = m.end()
        if m.group("num"):
            toks.append(("num", parse_number(m.group("num"))))
        elif m.group("sym"):
            toks.append(("sym", m.group("sym").lower()))
        elif m.group("char"):
            toks.append(("num", ord(m.group("char")[1])))
        elif m.group("str"):
            toks.append(("str", m.group("str")[1:-1]))
        else:
            toks.append(("op", m.group("op")))
    return toks


def parse_number(t):
    tl = t.lower()
    if tl.endswith("h"):
        v = int(tl[:-1], 16)
    elif tl.endswith("b"):
        v = int(tl[:-1], 2)
    elif tl.endswith("o"):
        v = int(tl[:-1], 8)
    elif tl.endswith("d"):
        v = int(tl[:-1], 10)
    else:
        v = int(tl, 10)
    if v > 0xFFFF:
        raise AsmError("constant too large: %s" % t)
    return v


class ExprEval:
    """Precedence (AS): | < & < + - < * / < unary (~ -)."""

    def __init__(self, toks, symtab, here, pass2):
        self.t = list(toks)
        self.i = 0
        self.symbols = symtab
        self.here = here
        self.pass2 = pass2

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else (None, None)

    def eat(self, val):
        if self.peek()[1] == val:
            self.i += 1
            return True
        return False

    def parse(self):
        v = self.p_or()
        if self.i != len(self.t):
            raise AsmError("trailing tokens in expression: %r" % (self.t[self.i:],))
        return v & 0xFFFF

    def p_or(self):
        v = self.p_and()
        while self.eat("|"):
            v = v | self.p_and()
        return v

    def p_and(self):
        v = self.p_add()
        while self.eat("&"):
            v = v & self.p_add()
        return v

    def p_add(self):
        v = self.p_mul()
        while True:
            if self.eat("+"):
                v = v + self.p_mul()
            elif self.eat("-"):
                v = v - self.p_mul()
            else:
                return v

    def p_mul(self):
        v = self.p_un()
        while True:
            if self.eat("*"):
                v = v * self.p_un()
            elif self.eat("/"):
                d = self.p_un()
                if d == 0:
                    raise AsmError("division by zero")
                v = int(v / d)
            else:
                return v

    def p_un(self):
        if self.eat("~"):
            return (~self.p_un()) & 0xFFFF
        if self.eat("-"):
            return (-self.p_un()) & 0xFFFF
        if self.eat("+"):
            return self.p_un()
        return self.p_atom()

    def p_atom(self):
        kind, val = self.peek()
        if kind == "num":
            self.i += 1
            return val
        if kind == "op" and val == "(":
            self.i += 1
            v = self.p_or()
            if not self.eat(")"):
                raise AsmError("missing )")
            return v
        if kind == "op" and val == "$":
            self.i += 1
            return self.here
        if kind == "sym":
            self.i += 1
            if val == "$":
                return self.here
            if val in self.symbols:
                return self.symbols[val]
            if not self.pass2:
                return 0
            raise AsmError("undefined symbol %r" % val)
        raise AsmError("unexpected token %r" % (val,))


def eval_expr(toks, symtab, here, pass2):
    return ExprEval(toks, symtab, here, pass2).parse()


def split_operands(s):
    parts, cur, in_str = [], "", False
    for ch in s:
        if ch == '"':
            in_str = not in_str
        if ch == "," and not in_str:
            parts.append(cur.strip())
            cur = ""
        else:
            cur += ch
    if cur.strip():
        parts.append(cur.strip())
    return parts


def raw_is_label(line):
    """True if the first token of the line is a colon-terminated label."""
    i = 0
    while i < len(line) and line[i] in " \t":
        i += 1
    j = i
    while j < len(line) and line[j] not in " \t:":
        j += 1
    return j < len(line) and line[j] == ":"


def split_first_word(s):
    """Return (word, rest) where word is the first non-space token
    and rest is the raw remainder of the string (strings preserved)."""
    i = 0
    while i < len(s) and s[i] in " \t":
        i += 1
    j = i
    in_str = False
    while j < len(s):
        if s[j] == '"':
            in_str = not in_str
        if not in_str and (s[j] in " \t" or s[j] == ":"):
            break
        j += 1
    word = s[i:j]
    rest = s[j:]
    if rest.startswith(":"):
        rest = rest[1:]
    return word, rest


class Assembler:
    def __init__(self, defines=None):
        self.defines = {k.lower(): v for k, v in (defines or {}).items()}
        self.segments = []
        self.redefs = []

    def assemble(self, path, origin=0x0100):
        with open(path) as f:
            lines = f.read().splitlines()
        for self.pass_no in (1, 2):
            self.ended = False
            self.cond_stack = []
            self.segments = []
            if self.pass_no == 1:
                self.symbols = dict(self.defines)
            seg_start = origin
            out = bytearray()
            addr = origin
            for ln, raw in enumerate(lines, 1):
                if self.ended:
                    break
                line = strip_comment(raw)
                if not line.strip():
                    continue
                addr, out, seg_start = self._line(
                    line, addr, out, seg_start, ln, raw)
            if out:
                self.segments.append((seg_start, bytes(out)))
        self._lines = lines
        return self

    # -------------------------------------------------------------- line
    def _line(self, line, addr, out, seg_start, ln, raw):
        active = all(c for c, _ in self.cond_stack)
        word, rest = split_first_word(line)
        w = word.lower() if word else ""

        # conditional directives (processed even when inactive)
        if w in ("if", "ifdef", "ifndef"):
            if not active:
                self.cond_stack.append((False, True))
                return addr, out, seg_start
            if w == "ifdef":
                sym, _ = split_first_word(rest)
                v = sym.lower() in self.symbols
            elif w == "ifndef":
                sym, _ = split_first_word(rest)
                v = sym.lower() not in self.symbols
            else:
                v = eval_expr(tokenize_expr(rest), self.symbols, addr, self.pass_no == 2) != 0
            self.cond_stack.append((v, v))
            return addr, out, seg_start
        if w == "else":
            if not self.cond_stack:
                raise AsmError("line %d: else without if" % ln)
            c, taken = self.cond_stack.pop()
            self.cond_stack.append((c and not taken, not taken))
            return addr, out, seg_start
        if w == "endif":
            if not self.cond_stack:
                raise AsmError("line %d: endif without if" % ln)
            self.cond_stack.pop()
            return addr, out, seg_start
        if not active:
            return addr, out, seg_start

        # label?
        label = None
        opcode, operands = "", ""
        word2, rest2 = split_first_word(rest)
        w2 = word2.lower() if word2 else ""
        if word and (raw_is_label(line) or not self._is_op(w)):
            # leading token is a label (colon optional per AS)
            label = word
            opcode, operands = w2, rest2
        elif word:
            opcode, operands = w, rest
        if label is None and word and word.endswith(":"):
            pass
        if label is not None and opcode not in ("equ", "set"):
            self._define(label, addr, ln)

        if not opcode:
            return addr, out, seg_start  # bare label line
        opcode = opcode.lstrip(".")

        here = addr
        if opcode in ("equ", "set"):
            val = eval_expr(tokenize_expr(operands), self.symbols, here, self.pass_no == 2)
            self._define(label or "__eq__", val, ln)
            return addr, out, seg_start
        if opcode == "org":
            val = eval_expr(tokenize_expr(operands), self.symbols, here, self.pass_no == 2)
            if out:
                self.segments.append((seg_start, bytes(out)))
                out = bytearray()
            return val, out, val
        if opcode in ("cpu", "title", "page", "public", "extrn", "list", "nolist"):
            return addr, out, seg_start
        if opcode == "end":
            self.ended = True
            return addr, out, seg_start

        if opcode == "db":
            data = self._db(operands, here, ln)
        elif opcode == "dw":
            data = bytearray()
            for item in split_operands(operands):
                v = eval_expr(tokenize_expr(item), self.symbols, here, self.pass_no == 2)
                data += bytes((v & 0xFF, (v >> 8) & 0xFF))
        elif opcode == "ds":
            k = operands.strip().lower()
            if k == "byte":
                n = 1
            elif k == "word":
                n = 2
            else:
                n = eval_expr(tokenize_expr(operands), self.symbols, here, self.pass_no == 2)
            data = bytes(n)
        else:
            data = self._instruction(opcode, operands, here, ln)
        out += data
        return addr + len(data), out, seg_start

    def _is_op(self, w):
        return w.lstrip(".") in OPCODES or w.lstrip(".") in DIRECTIVES

    def _db(self, operand_str, here, ln):
        data = bytearray()
        for item in split_operands(operand_str):
            toks = tokenize_expr(item)
            if toks and toks[0][0] == "str":
                if len(toks) > 1:
                    raise AsmError("line %d: bad db operand %r" % (ln, item))
                data += toks[0][1].encode("latin-1")
            else:
                v = eval_expr(toks, self.symbols, here, self.pass_no == 2)
                data.append(v & 0xFF)
        return data

    def _instruction(self, opcode, operand_str, here, ln):
        p2 = self.pass_no == 2
        ops = split_operands(operand_str)
        if opcode == "mov":
            d, s = ops[0].lower(), ops[1].lower()
            if d == "m" and s == "m":
                raise AsmError("line %d: mov m,m" % ln)
            return bytes((0x40 + REGS[d] * 8 + REGS[s],))
        if opcode == "mvi":
            d = ops[0].lower()
            imm = eval_expr(tokenize_expr(ops[1]), self.symbols, here, p2)
            return bytes((0x06 + REGS[d] * 8, imm & 0xFF))
        if opcode == "lxi":
            d = ops[0].lower()
            imm = eval_expr(tokenize_expr(ops[1]), self.symbols, here, p2)
            return bytes((0x01 + RP_LXI[d] * 16, imm & 0xFF, (imm >> 8) & 0xFF))
        if opcode in ALU_SRC:
            return bytes((ALU_SRC[opcode] + REGS[ops[0].lower()],))
        if opcode in ALU_IMM:
            imm = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((ALU_IMM[opcode], imm & 0xFF))
        if opcode in ADDR_OP:
            imm = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((ADDR_OP[opcode], imm & 0xFF, (imm >> 8) & 0xFF))
        if opcode in JCC:
            imm = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((JCC[opcode], imm & 0xFF, (imm >> 8) & 0xFF))
        if opcode in CCC:
            imm = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((CCC[opcode], imm & 0xFF, (imm >> 8) & 0xFF))
        if opcode == "rst":
            n = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((0xC7 + n * 8,))
        if opcode == "in":
            n = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((0xDB, n & 0xFF))
        if opcode == "out":
            n = eval_expr(tokenize_expr(ops[0]), self.symbols, here, p2)
            return bytes((0xD3, n & 0xFF))
        if opcode == "inr":
            return bytes((INR[ops[0].lower()],))
        if opcode == "dcr":
            return bytes((DCR[ops[0].lower()],))
        if opcode == "dad":
            return bytes((DAD[ops[0].lower()],))
        if opcode == "inx":
            return bytes((INX[ops[0].lower()],))
        if opcode == "dcx":
            return bytes((DCX[ops[0].lower()],))
        if opcode == "stax":
            return bytes((STAX[ops[0].lower()],))
        if opcode == "ldax":
            return bytes((LDAX[ops[0].lower()],))
        if opcode == "push":
            return bytes((PUSH[ops[0].lower()],))
        if opcode == "pop":
            return bytes((POP[ops[0].lower()],))
        if opcode in ONE_BYTE:
            return bytes((ONE_BYTE[opcode],))
        raise AsmError("line %d: unknown opcode %r (operands %r)" % (ln, opcode, operand_str))

    def _define(self, label, val, ln):
        key = label.lower()
        if self.pass_no == 2 and key in self.symbols and key not in self.defines \
                and self.symbols[key] != (val & 0xFFFF):
            # forward-referenced equates legitimately update in pass 2;
            # anything that already had a pass-1 value should not move
            self.redefs.append((ln, label, self.symbols[key], val & 0xFFFF))
        self.symbols[key] = val & 0xFFFF

    # ------------------------------------------------------------ output
    def image(self):
        segs = [(s, bytes(b)) for s, b in self.segments if b]
        return sorted(segs)

    def end_addr(self):
        return max(s + len(b) for s, b in self.image())

    def flat(self):
        segs = self.image()
        lo = min(s for s, _ in segs)
        hi = max(s + len(b) for s, b in segs)
        buf = bytearray(hi - lo)
        for s, b in segs:
            buf[s - lo:s - lo + len(b)] = b
        return lo, bytes(buf)

    def symbol(self, name):
        return self.symbols.get(name.lower())


def assemble_file(path, origin=0x0100, defines=None):
    return Assembler(defines).assemble(path, origin)


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(description="asm80: two-pass 8080 cross-assembler (AS-subset)")
    ap.add_argument("source")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--origin", default="0100h")
    ap.add_argument("-D", action="append", default=[], metavar="SYM=VAL")
    args = ap.parse_args(argv)
    defines = {}
    for d in args.D:
        k, _, v = d.partition("=")
        defines[k] = int(v, 0) if v else 1
    origin = eval_expr(tokenize_expr(args.origin), {}, 0, True)
    asm = Assembler(defines).assemble(args.source, origin)
    lo, flat = asm.flat()
    with open(args.output, "wb") as f:
        f.write(flat)
    print("origin 0x%04X, image %d bytes, end 0x%04X" % (lo, len(flat), lo + len(flat)))
    for k in ("bios", "bdosl", "nxtar"):
        if asm.symbol(k) is not None:
            print("  %s = 0x%04X" % (k, asm.symbol(k)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))