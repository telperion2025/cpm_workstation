#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""cc80 — a C subset cross-compiler for CPM_Workstation.

Compiles the C subset of docs/03-cc80-spec.md into 8080 assembly in
our asm80 (AS-subset) syntax; assemble with tools/asm80.py to get a
.COM that runs under the real DRI CCP.

    cc80.py -o hello.asm hello.c
    asm80.py -o hello.com --origin 0100h hello.asm

Semantic reference/donor: GCC (expression grammar, usual arithmetic
conversions, identifier scoping).  See LICENSES/ for the licensing
split: this tool is MIT; anything taken verbatim from GCC sources
remains GPL-3.0-or-later.

v0 subset (see docs/03-cc80-spec.md):
  * types: int (16-bit), char (8-bit), void, pointers, 1-D arrays
  * no preprocessor, structs, switch, sizeof, floats, typedef,
    function pointers, or recursion (compile-time checked)
  * statements: if/else, while, do/while, for, return, break, continue
  * comparisons are UNSIGNED (explicit sign tests are [TBD v1])
  * runtime: putchar, getchar, puts, printnum (unsigned), exit
"""
import argparse
import sys


class CcError(Exception):
    pass


# =====================================================================
# Lexer
# =====================================================================
KEYWORDS = {"int", "char", "void", "if", "else", "while", "for", "do",
            "return", "break", "continue"}
TWO_CHAR = {"==", "!=", "<=", ">=", "&&", "||", "++", "--", "+=", "-=",
            "*=", "/=", "%=", "&=", "|=", "^=", "<<", ">>"}
THREE_CHAR = {"<<=", ">>="}


def lex(src):
    toks = []
    i, line = 0, 1
    n = len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
        elif c in " \t\r\f\v":
            i += 1
        elif c == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            i += 2
            while i + 1 < n and not (src[i] == "*" and src[i + 1] == "/"):
                if src[i] == "\n":
                    line += 1
                i += 1
            if i + 1 >= n:
                raise CcError("line %d: unterminated comment" % line)
            i += 2
        elif c.isdigit():
            j = i
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            text = src[i:j]
            if text.lower().startswith("0x"):
                val = int(text, 16)
            elif text.startswith("0") and len(text) > 1:
                val = int(text, 8)
            else:
                val = int(text, 10)
            if val > 0xFFFF:
                raise CcError("line %d: literal %s exceeds 16 bits" %
                              (line, text))
            toks.append(("num", val, line))
            i = j
        elif c.isalpha() or c == "_":
            j = i
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            word = src[i:j]
            toks.append(("kw" if word in KEYWORDS else "id", word, line))
            i = j
        elif c == '"':
            j = i + 1
            chars = []
            while j < n and src[j] != '"':
                if src[j] == "\\":
                    j += 1
                    if j >= n:
                        raise CcError("line %d: bad escape" % line)
                    e = src[j]
                    if e == "n":
                        chars.append(10)
                    elif e == "t":
                        chars.append(9)
                    elif e == "r":
                        chars.append(13)
                    elif e == "0":
                        chars.append(0)
                    elif e == "\\":
                        chars.append(92)
                    elif e == '"':
                        chars.append(34)
                    else:
                        chars.append(ord(e))
                elif src[j] == "\n":
                    raise CcError("line %d: newline in string" % line)
                else:
                    chars.append(ord(src[j]))
                j += 1
            if j >= n:
                raise CcError("line %d: unterminated string" % line)
            toks.append(("str", chars, line))
            i = j + 1
        elif c == "'":
            j = i + 1
            ch = None
            if j < n and src[j] == "\\" and j + 1 < n:
                mapping = {"n": 10, "t": 9, "r": 13, "0": 0, "\\": 92, "'": 39}
                ch = mapping.get(src[j + 1])
                if ch is None:
                    raise CcError("line %d: bad char escape" % line)
                j += 2
            elif j < n and src[j] != "'":
                ch = ord(src[j])
                j += 1
            else:
                raise CcError("line %d: bad char literal" % line)
            if j >= n or src[j] != "'":
                raise CcError("line %d: unterminated char literal" % line)
            toks.append(("num", ch, line))
            i = j + 1
        else:
            if src[i:i + 3] in THREE_CHAR:
                toks.append(("op", src[i:i + 3], line))
                i += 3
            elif src[i:i + 2] in TWO_CHAR:
                toks.append(("op", src[i:i + 2], line))
                i += 2
            elif c in "+-*/%&|^~!<>=?:;,.()[]{}":
                toks.append(("op", c, line))
                i += 1
            else:
                raise CcError("line %d: stray character %r" % (line, c))
    toks.append(("eof", None, line))
    return toks


# =====================================================================
# Types and symbols
# =====================================================================
class CType:
    """base: 'int' or 'char'.  depth: pointer level.
    array: element count (None = not an array)."""

    def __init__(self, base, depth=0, array=None):
        self.base = base
        self.depth = depth
        self.array = array

    @property
    def base_size(self):
        return 1 if self.base == "char" else 2

    @property
    def size(self):
        if self.array is not None:
            return self.array * self.base_size
        return self.base_size

    def is_char(self):
        return self.depth == 0 and self.array is None and self.base == "char"

    def is_void(self):
        return self.base == "void" and self.depth == 0 and self.array is None

    def _ptr(self):
        """Pointer to this type (also the decay of an array)."""
        return CType(self.base, self.depth + 1, None)

    def deref(self):
        """Type of *p / element type of an array."""
        if self.array is not None:
            return CType(self.base, self.depth, None)
        if self.depth > 0:
            return CType(self.base, self.depth - 1)
        raise CcError("cannot dereference non-pointer")

    def __repr__(self):
        return "CType(%s,d%d,a%r)" % (self.base, self.depth, self.array)


class Symbol:
    def __init__(self, name, ctype, label):
        self.name = name
        self.ctype = ctype
        self.label = label


class Scope:
    def __init__(self, parent=None):
        self.parent = parent
        self.syms = {}

    def find(self, name):
        s = self
        while s:
            if name in s.syms:
                return s.syms[name]
            s = s.parent
        return None

    def declare(self, name, ctype, label):
        if name in self.syms:
            raise CcError("duplicate declaration of %r" % name)
        sym = Symbol(name, ctype, label)
        self.syms[name] = sym
        return sym


# =====================================================================
# Parser -> AST (tuples)
# =====================================================================
class Parser:
    def __init__(self, toks):
        self.toks = toks
        self.i = 0

    def tok(self):
        return self.toks[self.i]

    def peek(self, k=0):
        return self.toks[min(self.i + k, len(self.toks) - 1)]

    def at_op(self, *ops):
        t = self.tok()
        return t[0] == "op" and t[1] in ops

    def at_kw(self, *kws):
        t = self.tok()
        return t[0] == "kw" and t[1] in kws

    def at_eof(self):
        return self.tok()[0] == "eof"

    def eat(self):
        t = self.toks[self.i]
        self.i += 1
        return t

    def expect_op(self, op):
        t = self.eat()
        if t[0] != "op" or t[1] != op:
            raise CcError("line %d: expected %r, got %r" % (t[2], op, t[1]))

    def expect_id(self):
        t = self.eat()
        if t[0] != "id":
            raise CcError("line %d: expected identifier, got %r" %
                          (t[2], t[1]))
        return t[1]

    # -- declarations --------------------------------------------------
    def translation_unit(self):
        decls = []
        while not self.at_eof():
            decls.append(self.top_decl())
        return decls

    def base_type(self):
        t = self.eat()
        if t[0] != "kw" or t[1] not in ("int", "char", "void"):
            raise CcError("line %d: expected a type, got %r" % (t[2], t[1]))
        return t[1]

    def declarator(self, base):
        depth = 0
        while self.at_op("*"):
            self.eat()
            depth += 1
        name = self.expect_id()
        array = None
        if self.at_op("["):
            self.eat()
            t = self.eat()
            if t[0] != "num":
                raise CcError("line %d: array size must be a constant" % t[2])
            if t[1] <= 0:
                raise CcError("line %d: bad array size %d" % (t[2], t[1]))
            array = t[1]
            self.expect_op("]")
        if base == "void" and depth == 0 and array is None:
            raise CcError("line %d: %r is a bare void" % (t[2], name))
        return name, CType(base, depth, array)

    def top_decl(self):
        base = self.base_type()
        name, ctype = self.declarator(base)
        if self.at_op("("):
            return self.func_decl(name, ctype)
        items = [(name, ctype, self.var_init(ctype) if self.at_op("=")
                  else None)]
        while self.at_op(","):
            self.eat()
            n2, ct2 = self.declarator(base)
            init = self.var_init(ct2) if self.at_op("=") else None
            items.append((n2, ct2, init))
        self.expect_op(";")
        return ("globals", items)

    def var_init(self, ctype):
        t = self.tok()
        if t[0] == "str" and ctype.base == "char" and \
                (ctype.depth == 1 or (ctype.array is not None and
                                      ctype.depth == 0)):
            self.eat()
            return ("str", t[1])
        if ctype.array is not None and self.at_op("{"):
            self.eat()
            vals = []
            while True:
                v = self.eat()
                if v[0] != "num":
                    raise CcError("line %d: array initialiser must be "
                                  "a constant" % v[2])
                vals.append(v[1])
                if self.at_op(","):
                    self.eat()
                    continue
                break
            self.expect_op("}")
            if len(vals) > ctype.array:
                raise CcError("line %d: too many initialisers" % v[2])
            return ("arr", vals)
        if self.at_op("{"):
            raise CcError("line %d: brace initialiser not allowed here"
                          % t[2])
        return self.cond()

    def func_decl(self, name, rtype):
        if rtype.array is not None or rtype.depth > 0:
            raise CcError("function %r cannot return array/pointer" % name)
        self.expect_op("(")
        params = []
        if not self.at_op(")"):
            while True:
                pbase = self.base_type()
                pname, ptype = self.declarator(pbase)
                if ptype.array is not None:
                    if ptype.depth > 0:
                        raise CcError("array-of-pointers parameter "
                                      "not supported")
                    ptype = CType(ptype.base, 1, None)  # T a[] -> T*
                params.append((pname, ptype))
                if self.at_op(","):
                    self.eat()
                    continue
                break
        self.expect_op(")")
        self.expect_op("{")
        locals_ = self.local_decls()
        body = self.block_stmts()
        return ("func", rtype, name, params, locals_, body)

    def local_decls(self):
        out = []
        while self.at_kw("int", "char", "void"):
            base = self.base_type()
            while True:
                name, ctype = self.declarator(base)
                if self.at_op("="):
                    self.eat()
                    out.append(("local", name, ctype, self.assignment()))
                else:
                    out.append(("local", name, ctype, None))
                if self.at_op(","):
                    self.eat()
                    continue
                break
            self.expect_op(";")
        return out

    # -- statements ---------------------------------------------------
    def block_stmts(self):
        stmts = []
        while not self.at_op("}"):
            if self.at_eof():
                raise CcError("unexpected end of file inside a block")
            if self.at_kw("int", "char", "void"):
                raise CcError("line %d: declarations are only allowed at "
                              "the top of a function" % self.tok()[2])
            stmts.append(self.statement())
        self.expect_op("}")
        return stmts

    def statement(self):
        if self.at_op("{"):
            self.eat()
            return ("block", self.block_stmts())
        if self.at_kw("if"):
            self.eat()
            self.expect_op("(")
            cond = self.cond()
            self.expect_op(")")
            then = self.statement()
            other = None
            if self.at_kw("else"):
                self.eat()
                other = self.statement()
            return ("if", cond, then, other)
        if self.at_kw("while"):
            self.eat()
            self.expect_op("(")
            cond = self.cond()
            self.expect_op(")")
            return ("while", cond, self.statement())
        if self.at_kw("do"):
            self.eat()
            body = self.statement()
            self.expect_kw("while")
            self.expect_op("(")
            cond = self.cond()
            self.expect_op(")")
            self.expect_op(";")
            return ("dowhile", body, cond)
        if self.at_kw("for"):
            self.eat()
            self.expect_op("(")
            init = None if self.at_op(";") else self.expr()
            self.expect_op(";")
            cond = None if self.at_op(";") else self.cond()
            self.expect_op(";")
            step = None if self.at_op(")") else self.expr()
            self.expect_op(")")
            return ("for", init, cond, step, self.statement())
        if self.at_kw("return"):
            self.eat()
            val = None if self.at_op(";") else self.expr()
            self.expect_op(";")
            return ("return", val)
        if self.at_kw("break"):
            self.eat()
            self.expect_op(";")
            return ("break",)
        if self.at_kw("continue"):
            self.eat()
            self.expect_op(";")
            return ("continue",)
        if self.at_op(";"):
            self.eat()
            return ("nop",)
        expr = self.expr()
        self.expect_op(";")
        return ("expr", expr)

    # -- expressions --------------------------------------------------
    def cond(self):
        return self.expr()

    def expr(self):
        node = self.assignment()
        while self.at_op(","):
            self.eat()
            node = ("comma", node, self.assignment())
        return node

    def assignment(self):
        left = self.logic_or()
        t = self.tok()
        if t[0] == "op" and t[1] == "=":
            self.eat()
            return ("assign", left, self.assignment())
        if t[0] == "op" and t[1] in ("+=", "-=", "*=", "/=", "%=", "&=",
                                     "|=", "^=", "<<=", ">>="):
            self.eat()
            return ("opassign", t[1], left, self.assignment())
        return left

    def logic_or(self):
        node = self.logic_and()
        while self.at_op("||"):
            self.eat()
            node = ("or", node, self.logic_and())
        return node

    def logic_and(self):
        node = self.bit_or()
        while self.at_op("&&"):
            self.eat()
            node = ("and", node, self.bit_or())
        return node

    def bit_or(self):
        node = self.bit_xor()
        while self.at_op("|"):
            self.eat()
            node = ("bin", "|", node, self.bit_xor())
        return node

    def bit_xor(self):
        node = self.bit_and()
        while self.at_op("^"):
            self.eat()
            node = ("bin", "^", node, self.bit_and())
        return node

    def bit_and(self):
        node = self.equality()
        while self.at_op("&"):
            self.eat()
            node = ("bin", "&", node, self.equality())
        return node

    def equality(self):
        node = self.relational()
        while self.at_op("==", "!="):
            op = self.eat()[1]
            node = ("bin", op, node, self.relational())
        return node

    def relational(self):
        node = self.shift()
        while self.at_op("<", ">", "<=", ">="):
            op = self.eat()[1]
            node = ("bin", op, node, self.shift())
        return node

    def shift(self):
        node = self.additive()
        while self.at_op("<<", ">>"):
            op = self.eat()[1]
            node = ("bin", op, node, self.additive())
        return node

    def additive(self):
        node = self.multiplicative()
        while self.at_op("+", "-"):
            op = self.eat()[1]
            node = ("bin", op, node, self.multiplicative())
        return node

    def multiplicative(self):
        node = self.unary()
        while self.at_op("*", "/", "%"):
            op = self.eat()[1]
            node = ("bin", op, node, self.unary())
        return node

    def unary(self):
        if self.at_op("-"):
            self.eat()
            return ("neg", self.unary())
        if self.at_op("!"):
            self.eat()
            return ("not", self.unary())
        if self.at_op("*"):
            self.eat()
            return ("deref", self.unary())
        if self.at_op("&"):
            self.eat()
            return ("addr", self.unary())
        if self.at_op("++"):
            self.eat()
            return ("preinc", self.unary())
        if self.at_op("--"):
            self.eat()
            return ("predec", self.unary())
        return self.postfix()

    def postfix(self):
        node = self.primary()
        while True:
            if self.at_op("["):
                self.eat()
                idx = self.expr()
                self.expect_op("]")
                node = ("index", node, idx)
            elif self.at_op("("):
                self.eat()
                args = []
                if not self.at_op(")"):
                    while True:
                        args.append(self.assignment())
                        if self.at_op(","):
                            self.eat()
                            continue
                        break
                self.expect_op(")")
                node = ("call", node, args)
            elif self.at_op("++"):
                self.eat()
                node = ("postinc", node)
            elif self.at_op("--"):
                self.eat()
                node = ("postdec", node)
            else:
                return node

    def primary(self):
        t = self.tok()
        if t[0] == "num":
            self.eat()
            return ("num", t[1])
        if t[0] == "str":
            self.eat()
            return ("strlit", t[1])
        if t[0] == "id":
            self.eat()
            return ("id", t[1], t[2])
        if self.at_op("("):
            self.eat()
            node = self.expr()
            self.expect_op(")")
            return node
        raise CcError("line %d: unexpected %r in expression" %
                      (t[2], t[1]))


# =====================================================================
# Runtime library (emitted verbatim into every program)
# =====================================================================
RUNTIME_ASM = """\
; ---- cc80 runtime: static frames, HL return value ----------------
	jmp	_rt_start

_c_putchar:
	lhld	_rt_putchar_i
	mov	e,l
	mvi	c,2
	call	5
	lhld	_rt_putchar_i
	ret

_c_getchar:
	mvi	c,1
	call	5
	mov	l,a
	mvi	h,0
	ret

_c_puts:
	lhld	_rt_puts_s
	lxi	d,_rt_buf
_rt_p1:	mov	a,m
	ora	a
	jz	_rt_p2
	stax	d
	inx	h
	inx	d
	jmp	_rt_p1
_rt_p2:	mvi	a,'$'
	stax	d
	mvi	c,9
	lxi	d,_rt_buf
	call	5
	lxi	h,0
	ret

_c_printnum:
	lhld	_rt_printnum_i
	lxi	b,_rt_num+6
	mvi	a,'$'
	stax	b
	mov	a,h
	ora	l
	jnz	_rt_n1
	mvi	a,'0'
	dcx	b
	stax	b
	jmp	_rt_n2
_rt_n1:	lxi	d,10
_rt_n1a:	mov	a,h
	ora	l
	jz	_rt_n2
	push	b
	push	d
	call	_c_div
	mov	a,e
	adi	'0'
	pop	d
	pop	b
	dcx	b
	stax	b
	jmp	_rt_n1a
_rt_n2:	mov	e,c
	mov	d,b
	mvi	c,9
	call	5
	lxi	h,0
	ret

_c_exit:
	jmp	0

; _c_mul: HL = HL * BC (low 16 bits, unsigned)
_c_mul:
	mov	a,b
	ora	c
	jnz	_cm0
	lxi	h,0
	ret
_cm0:	xchg			; DE = multiplicand (old HL), BC = multiplier
	lxi	h,0		; HL = product
	mvi	a,16
	push	psw
_cm1:	mov	a,b
	ana	a		; clear carry so the shift is logical
	rar
	mov	b,a
	mov	a,c
	rar
	mov	c,a		; BC (multiplier) >>= 1; carry = its LSB
	jnc	_cm2
	dad	d		; product += multiplicand (scaled)
_cm2:	mov	a,e
	ana	a		; clear carry; kill any dad carry
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a		; DE (multiplicand) <<= 1
	pop	psw
	dcr	a
	push	psw
	jnz	_cm1
	pop	psw
	ret

; _c_div: HL = HL / DE, DE = HL % DE (unsigned; x/0 = 0, rem 0)
_c_div:
	mov	a,d
	ora	e
	jnz	_cd1
	lxi	h,0
	ret
_cd1:	mvi	a,16
	push	psw
	lxi	b,0		; BC = remainder, starts 0
_cd2:	mov	a,h
	ana	a		; clear carry: quotient shifts in a 0 bit
	mov	a,l
	ral
	mov	l,a
	mov	a,h
	ral
	mov	h,a		; Q <<= 1; carry = Q's old bit 15
	mov	a,c
	ral
	mov	c,a
	mov	a,b
	ral
	mov	b,a		; R = R*2 + Q's old bit 15
	mov	a,b
	cmp	d
	jc	_cd3
	jnz	_cd4
	mov	a,c
	cmp	e
	jc	_cd3
_cd4:	mov	a,c
	sub	e
	mov	c,a
	mov	a,b
	sbb	d
	mov	b,a		; R -= DE
	inr	l		; quotient bit := 1
_cd3:	pop	psw
	dcr	a
	push	psw
	jnz	_cd2
	pop	psw
	mov	d,b
	mov	e,c
	ret

; _c_shl: HL <<= DE ; _c_shr: HL >>= DE (logical)
_c_shl:
	mov	a,d
	ora	e
	rz
	mov	a,e
	cpi	16
	jnc	_cs0
_cs1:	dad	h
	dcr	e
	jnz	_cs1
	ret
_c_shr:
	mov	a,d
	ora	e
	rz
	mov	a,e
	cpi	16
	jnc	_cs0
_cs2:	mov	a,h
	ora	a
	rar
	mov	h,a
	mov	a,l
	rar
	mov	l,a
	dcr	e
	jnz	_cs2
	ret
_cs0:	lxi	h,0
	ret

_rt_start:
	lxi	sp,_rt_stack_top
	call	_c_main
	jmp	0
"""


# =====================================================================
# Code generator
# =====================================================================
# argument slot label(s) per builtin (must match RUNTIME_ASM)
BUILTIN_SLOTS = {
    "putchar": ["_rt_putchar_i"],
    "getchar": [],
    "puts": ["_rt_puts_s"],
    "printnum": ["_rt_printnum_i"],
    "exit": [],
}

BUILTINS = {
    "putchar": ("void", [CType("char", 0)]),
    "getchar": ("char", []),
    "puts": ("void", [CType("char", 1)]),
    "printnum": ("void", [CType("int", 0)]),
    "exit": ("void", []),
}


class Codegen:
    def __init__(self, decls):
        self.decls = decls
        self.out = []
        self.data = []
        self.globals = {}          # name -> Symbol
        self.funcs = {}            # name -> (rettype, [param types])
        self.strings = []           # (label, bytes)
        self.nlabel = 0
        self.cur_fn = None
        self.scopes = [Scope()]
        self.loop_stack = []        # (break_label, continue_label)
        self.calls = {}             # fn -> set of called user fns
        self.line = 0

    # -- emit helpers -------------------------------------------------
    def e(self, text):
        self.out.append("\t" + text)

    def lbl(self, name):
        self.out.append(name + ":")

    def raw(self, text):
        self.out.append(text)

    def newlabel(self, hint="L"):
        self.nlabel += 1
        return "_c_%s%d" % (hint, self.nlabel)

    def err(self, msg):
        raise CcError("line %d: %s" % (self.line, msg))

    # -- program ------------------------------------------------------
    def generate(self):
        self.raw(RUNTIME_ASM.rstrip())
        self.out.append("")
        # pass 1: collect signatures and globals
        for d in self.decls:
            if d[0] == "globals":
                for name, ctype, init in d[1]:
                    if name in self.globals or name in self.funcs:
                        self.err("redeclaration of %r" % name)
                    if ctype.array is None and init is not None and \
                            init[0] not in ("str",):
                        self.check_const(init, name)
                    self.globals[name] = Symbol(name, ctype,
                                                "_c_g_" + name)
            else:
                _, rtype, name, params, _lo, _bd = d
                if name in self.funcs or name in self.globals:
                    self.err("redeclaration of %r" % name)
                if name in BUILTINS:
                    self.err("cannot redefine builtin %r" % name)
                self.funcs[name] = (rtype, [p[1] for p in params])
        if "main" not in self.funcs:
            raise CcError("no main() defined")
        # pass 2: code
        for d in self.decls:
            if d[0] == "func":
                self.gen_func(d)
        # pass 3: data
        self.gen_data()
        self.out.append("")
        self.lbl("_rt_stack")
        self.e("ds\t128")
        self.lbl("_rt_stack_top")
        self.e("end")
        return "\n".join(self.out) + "\n"

    def check_const(self, init, name):
        if init[0] != "num":
            self.err("global %r: initialiser must be a constant" % name)

    # -- functions ----------------------------------------------------
    def gen_func(self, decl):
        _, rtype, name, params, locals_, body = decl
        self.cur_fn = name
        self.calls[name] = set()
        self.scopes = [Scope()]
        scope = self.scopes[-1]
        self.lbl("_c_" + name)
        for pname, ptype in params:
            scope.declare(pname, ptype, "_c_p_%s_%s" % (name, pname))
        for _k, lname, ltype, _init in locals_:
            if lname in scope.syms:
                self.err("duplicate local %r" % lname)
            scope.declare(lname, ltype, "_c_l_%s_%s" % (name, lname))
        for _k, lname, ltype, init in locals_:
            if init is not None:
                sym = scope.find(lname)
                self.gen_store(sym, self.gen_expr(init, want=ltype))
        for st in body:
            self.gen_stmt(st)
        if not (self.out and self.out[-1].lstrip() == "ret"):
            self.e("ret")
        # frame storage in data section
        for pname, ptype in params:
            self.data.append("_c_p_%s_%s:\tds\t2" % (name, pname))
        for _k, lname, ltype, _init in locals_:
            size = ltype.size if ltype.array is not None else ltype.base_size
            self.data.append("_c_l_%s_%s:\tds\t%d" % (name, lname, size))

    def gen_store(self, sym, val_hl_already=True):
        ct = sym.ctype
        if ct.base_size == 1:
            self.e("sta\t" + sym.label)
        else:
            self.e("shld\t" + sym.label)

    def ret_type(self, name):
        if name in self.funcs:
            return self.funcs[name][0]
        return BUILTINS[name][0]

    def param_types(self, name):
        if name in self.funcs:
            return self.funcs[name][1]
        return BUILTINS[name][1]

    # -- statements ---------------------------------------------------
    def gen_stmt(self, st):
        k = st[0]
        if k == "block":
            self.scopes.append(Scope(self.scopes[-1]))
            for s in st[1]:
                self.gen_stmt(s)
            self.scopes.pop()
        elif k == "nop":
            pass
        elif k == "expr":
            self.gen_expr(st[1])
        elif k == "if":
            _, cond, then, other = st
            self.gen_test(cond)
            lelse = self.newlabel()
            self.e("jz\t" + lelse)
            self.gen_stmt(then)
            if other is not None:
                lend = self.newlabel()
                self.e("jmp\t" + lend)
                self.lbl(lelse)
                self.gen_stmt(other)
                self.lbl(lend)
            else:
                self.lbl(lelse)
        elif k == "while":
            _, cond, body = st
            ltop = self.newlabel("W")
            lend = self.newlabel("W")
            self.lbl(ltop)
            self.gen_test(cond)
            self.e("jz\t" + lend)
            self.loop_stack.append((lend, ltop))
            self.gen_stmt(body)
            self.loop_stack.pop()
            self.e("jmp\t" + ltop)
            self.lbl(lend)
        elif k == "dowhile":
            _, body, cond = st
            ltop = self.newlabel("D")
            lcond = self.newlabel("D")
            lend = self.newlabel("D")
            self.lbl(ltop)
            self.loop_stack.append((lend, lcond))
            self.gen_stmt(body)
            self.loop_stack.pop()
            self.lbl(lcond)
            self.gen_test(cond)
            self.e("jnz\t" + ltop)
            self.lbl(lend)
        elif k == "for":
            _, init, cond, step, body = st
            ltop = self.newlabel("F")
            lstep = self.newlabel("F")
            lend = self.newlabel("F")
            if init is not None:
                self.gen_expr(init)
            self.lbl(ltop)
            if cond is not None:
                self.gen_test(cond)
                self.e("jz\t" + lend)
            self.loop_stack.append((lend, lstep))
            self.gen_stmt(body)
            self.loop_stack.pop()
            self.lbl(lstep)
            if step is not None:
                self.gen_expr(step)
            self.e("jmp\t" + ltop)
            self.lbl(lend)
        elif k == "return":
            _, val = st
            if val is not None:
                self.gen_expr(val)
            self.e("ret")
        elif k == "break":
            if not self.loop_stack:
                self.err("'break' outside a loop")
            self.e("jmp\t" + self.loop_stack[-1][0])
        elif k == "continue":
            if not self.loop_stack:
                self.err("'continue' outside a loop")
            self.e("jmp\t" + self.loop_stack[-1][1])
        else:
            self.err("internal: unknown statement %r" % (k,))

    def gen_test(self, cond):
        """Generate cond leaving Z set iff cond is false (value in HL)."""
        self.gen_expr(cond)
        self.e("mov\ta,h")
        self.e("ora\tl")

    # -- lvalues ------------------------------------------------------
    def gen_addr(self, node):
        """Leave the address of the lvalue in HL; return its CType."""
        k = node[0]
        if k == "id":
            _, name, line = node
            self.line = line
            sym = self.lookup(name)
            self.e("lxi\th," + sym.label)
            if sym.ctype.array is not None:
                return sym.ctype.deref()
            return sym.ctype
        if k == "deref":
            pt = self.gen_expr(node[1])   # pointer value = address
            if pt.depth == 0 and pt.array is None:
                self.err("cannot dereference a non-pointer")
            et = pt.deref()
            if et.is_void():
                self.err("cannot dereference void*")
            return et
        if k == "index":
            _, base, idx = node
            btype = self.gen_addr_of_indexable(base)
            scale = btype.base_size
            self.e("push\th")
            itype = self.gen_expr(idx)
            if itype.depth > 0 or itype.array is not None:
                self.err("array index cannot be a pointer")
            if scale == 2:
                self.e("dad\th")
            self.e("pop\td")
            self.e("dad\td")
            return btype
        self.err("expression is not assignable (node %r)" % (k,))

    def gen_addr_of_indexable(self, base):
        """Address of an array/pointer base; returns the element type."""
        if base[0] == "id":
            _, name, line = base
            self.line = line
            sym = self.lookup(name)
            if sym.ctype.array is not None or sym.ctype.depth > 0:
                self.e("lxi\th," + sym.label)
                return sym.ctype.deref()
            self.err("%r is not indexable" % name)
        if base[0] in ("deref", "index", "call", "strlit"):
            t = self.gen_expr(base)
            if t.depth > 0 or t.array is not None:
                return t.deref()
            self.err("cannot index a non-pointer expression")
        self.err("expression is not indexable")

    def lookup(self, name):
        for s in reversed(self.scopes):
            sym = s.find(name)
            if sym:
                return sym
        if name in self.globals:
            return self.globals[name]
        if name in self.funcs or name in BUILTINS:
            self.err("%r is a function, not a variable" % name)
        self.err("undeclared identifier %r" % name)

    def lookup_var(self, name):
        return self.lookup(name)

    # -- stores / loads ------------------------------------------------
    def load_hl(self, ctype):
        """Load the value pointed to by HL into HL."""
        if ctype.base_size == 1:
            self.e("mov\ta,m")
            self.e("mov\tl,a")
            self.e("mvi\th,0")
        else:
            self.e("mov\td,h")
            self.e("mov\te,l")
            self.e("ldax\td")
            self.e("mov\tl,a")
            self.e("inx\td")
            self.e("ldax\td")
            self.e("mov\th,a")

    def store_de(self, ctype):
        """Store HL into the word at DE (HL preserved)."""
        self.e("mov\ta,l")
        self.e("stax\td")
        if ctype.base_size == 2:
            self.e("inx\td")
            self.e("mov\ta,h")
            self.e("stax\td")

    def store_to(self, ctype, addr_on_stack=False):
        """Value in HL; address on top of the stack. Store and
        leave the value in HL."""
        if addr_on_stack:
            self.e("pop\td")
        self.store_de(ctype)

    # -- expressions --------------------------------------------------
    def gen_expr(self, node, want=None):
        """Emit code leaving the node's value in HL; return its CType."""
        k = node[0]
        if k == "num":
            _, v = node
            self.e("lxi\th,%d" % v)
            return CType("int", 0)
        if k == "strlit":
            _, chars = node
            label = "_c_str%d" % len(self.strings)
            self.strings.append((label, list(chars) + [0]))
            self.e("lxi\th," + label)
            return CType("char", 1)
        if k == "id":
            _, name, line = node
            self.line = line
            sym = self.lookup_var(name)
            ct = sym.ctype
            if ct.array is not None or ct.depth > 0:
                self.e("lxi\th," + sym.label)
                if ct.array is not None:
                    return ct._ptr()      # array decays to pointer
                return ct
            if ct.is_void():
                self.err("cannot use a void value")
            if ct.base_size == 1:
                self.e("lda\t" + sym.label)
                self.e("mov\tl,a")
                self.e("mvi\th,0")
            else:
                self.e("lhld\t" + sym.label)
            return ct
        if k == "comma":
            self.gen_expr(node[1])
            return self.gen_expr(node[2])
        if k == "deref":
            _, inner = node
            if inner[0] == "strlit":
                return self.gen_expr(inner)
            pt = self.gen_expr(inner)
            if pt.depth == 0 and pt.array is None:
                self.err("cannot dereference a non-pointer")
            et = pt.deref()
            if et.is_void():
                self.err("cannot dereference void*")
            self.load_hl(et)
            return et
        if k == "addr":
            _, target = node
            if target[0] == "id":
                _, name, line = target
                self.line = line
                sym = self.lookup_var(name)
                if sym.ctype.array is not None:
                    self.err("cannot take & of an array (it already "
                             "decays); use its name")
                self.e("lxi\th," + sym.label)
                return sym.ctype._ptr()
            if target[0] in ("index", "deref"):
                t = self.gen_addr(target)
                return t._ptr()
            self.err("& needs an lvalue")
        if k == "index":
            et = self.gen_addr(node)
            self.load_hl(et)
            return et
        if k == "assign":
            _, lhs, rhs = node
            lt = self.gen_addr(lhs)
            if lt.is_void():
                self.err("cannot assign to a void* target")
            self.e("push\th")
            rt = self.gen_expr(rhs, want=lt)
            if rt.is_void():
                self.err("cannot assign a void value")
            self.store_to(lt, addr_on_stack=True)
            return lt
        if k == "opassign":
            _, op, lhs, rhs = node
            return self.gen_opassign(op, lhs, rhs)
        if k == "bin":
            _, op, l, r = node
            return self.gen_bin(op, l, r)
        if k in ("and", "or"):
            return self.gen_logic(k, node[1], node[2])
        if k == "neg":
            return self.gen_neg(node[1])
        if k == "not":
            self.gen_expr(node[1])
            self.e("mov\ta,h")
            self.e("ora\tl")
            lt = self.newlabel("T")
            lf = self.newlabel("T")
            self.e("jnz\t" + lf)
            self.e("lxi\th,1")
            self.e("jmp\t" + lt)
            self.lbl(lf)
            self.e("lxi\th,0")
            self.lbl(lt)
            return CType("int", 0)
        if k in ("preinc", "predec", "postinc", "postdec"):
            return self.gen_incdec(k, node[1])
        if k == "call":
            return self.gen_call(node)
        self.err("internal: unhandled expression node %r" % (k,))

    # -- binary operators ----------------------------------------------
    def gen_bin(self, op, l, r):
        lt = self.peek_type(l)
        rt = self.peek_type(r)
        lptr = lt is not None and lt.depth > 0
        rptr = rt is not None and rt.depth > 0
        if op in ("+", "-") and (lptr or rptr):
            return self.gen_ptr_bin(op, l, r, lt, rt, lptr, rptr)
        if op in ("<<", ">>"):
            self.gen_expr(l)
            self.e("push\th")
            self.gen_expr(r)
            self.e("pop\td")            # left in DE, count in HL
            self.e("xchg")              # left in HL, count in DE
            self.e("call\t_c_shl" if op == "<<" else "call\t_c_shr")
            return CType("int", 0)
        self.gen_expr(l)
        self.e("push\th")
        self.gen_expr(r)
        self.e("pop\td")                # left in DE, right in HL
        if op == "+":
            self.e("dad\td")
            return CType("int", 0)
        if op == "-":
            self.emit_sub()
            return CType("int", 0)
        if op == "*":
            self.e("xchg")
            self.e("mov\tb,d")
            self.e("mov\tc,e")
            self.e("call\t_c_mul")
            return CType("int", 0)
        if op in ("/", "%"):
            self.e("xchg")              # left in HL, right in DE
            self.e("call\t_c_div")
            if op == "%":
                self.e("xchg")          # remainder DE -> HL
            return CType("int", 0)
        if op == "&":
            self.emit_bitwise("ana")
            return CType("int", 0)
        if op == "|":
            self.emit_bitwise("ora")
            return CType("int", 0)
        if op == "^":
            self.emit_bitwise("xra")
            return CType("int", 0)
        if op in ("==", "!=", "<", "<=", ">", ">="):
            return self.emit_cmp(op)
        self.err("internal: unknown binary op %r" % op)

    def emit_sub(self):
        """HL = DE - HL (both clobbered)."""
        self.e("mov\ta,e")
        self.e("sub\tl")
        self.e("mov\te,a")
        self.e("mov\ta,d")
        self.e("sbb\th")
        self.e("mov\td,a")
        self.e("xchg")

    def emit_bitwise(self, alu):
        self.e("mov\ta,e")
        self.e(alu + "\tl")
        self.e("mov\te,a")
        self.e("mov\ta,d")
        self.e(alu + "\th")
        self.e("mov\td,a")
        self.e("xchg")

    def emit_cmp(self, op):
        """left in DE, right in HL. Emit code setting HL to 0/1
        (unsigned comparison)."""
        lt = self.newlabel("CT")
        lf = self.newlabel("CF")
        lend = self.newlabel("CE")
        self.e("mov\ta,d")
        self.e("cmp\th")            # high bytes decide unless equal
        # carry => left_hi < right_hi; jnz => left_hi > right_hi
        if op in ("<", "<="):
            self.e("jc\t" + lt)
            self.e("jnz\t" + lf)
        elif op in (">", ">="):
            self.e("jc\t" + lf)
            self.e("jnz\t" + lt)
        elif op == "==":
            self.e("jc\t" + lf)
            self.e("jnz\t" + lf)
        else:  # "!="
            self.e("jc\t" + lt)
            self.e("jnz\t" + lt)
        # high bytes equal: compare low bytes; Z iff fully equal
        self.e("mov\ta,e")
        self.e("cmp\tl")
        if op == "<":
            self.e("jc\t" + lt)
            self.e("jmp\t" + lf)
        elif op == "<=":
            self.e("jc\t" + lt)
            self.e("jz\t" + lt)
            self.e("jmp\t" + lf)
        elif op == ">":
            self.e("jc\t" + lf)
            self.e("jz\t" + lf)
            self.e("jmp\t" + lt)
        elif op == ">=":
            self.e("jc\t" + lf)
            self.e("jmp\t" + lt)
        elif op == "==":
            self.e("jz\t" + lt)
            self.e("jmp\t" + lf)
        else:  # "!="
            self.e("jz\t" + lf)
            self.e("jmp\t" + lt)
        self.lbl(lt)
        self.e("lxi\th,1")
        self.e("jmp\t" + lend)
        self.lbl(lf)
        self.e("lxi\th,0")
        self.lbl(lend)
        return CType("int", 0)

    def gen_logic(self, kind, l, r):
        """Short-circuit && / ||; result is 0/1 in HL."""
        lt = self.newlabel("B")
        lf = self.newlabel("B")
        lend = self.newlabel("B")
        self.gen_expr(l)
        self.e("mov\ta,h")
        self.e("ora\tl")
        # left already decides?  (&&: false -> skip; ||: true -> skip)
        if kind == "and":
            self.e("jz\t" + lf)
        else:
            self.e("jnz\t" + lt)
        self.gen_expr(r)
        self.e("mov\ta,h")
        self.e("ora\tl")
        if kind == "and":
            self.e("jz\t" + lf)
            self.e("lxi\th,1")
        else:
            self.e("jnz\t" + lt)
            self.e("lxi\th,0")
        self.e("jmp\t" + lend)
        self.lbl(lt)
        self.e("lxi\th,1")
        self.e("jmp\t" + lend)
        self.lbl(lf)
        self.e("lxi\th,0")
        self.lbl(lend)
        return CType("int", 0)

    def gen_neg(self, inner):
        if inner[0] == "num":
            self.e("lxi\th,%d" % ((-inner[1]) & 0xFFFF))
            return CType("int", 0)
        self.gen_expr(inner)
        self.e("mov\ta,h")
        self.e("cma")
        self.e("mov\td,a")
        self.e("mov\ta,l")
        self.e("cma")
        self.e("mov\te,a")
        self.e("inx\td")
        self.e("xchg")
        return CType("int", 0)

    def gen_ptr_bin(self, op, l, r, lt, rt, lptr, rptr):
        if op == "+":
            if lptr and rptr:
                self.err("cannot add two pointers")
            pnode, inode = (l, r) if lptr else (r, l)
            ptype = lt if lptr else rt
            scale = ptype.deref().base_size
            self.gen_expr(pnode)
            self.e("push\th")
            self.gen_expr(inode)
            if scale == 2:
                self.e("dad\th")
            self.e("pop\td")
            self.e("dad\td")
            return ptype
        # op == "-"
        if lptr and not rptr:
            scale = lt.deref().base_size
            self.gen_expr(l)
            self.e("push\th")
            self.gen_expr(r)
            if scale == 2:
                self.e("dad\th")
            self.e("pop\td")
            self.emit_sub()
            return lt
        if rptr:
            self.err("cannot subtract a pointer from an int")
        self.err("internal: bad pointer binop")

    def peek_type(self, node):
        """Best-effort static type of a node, or None."""
        k = node[0]
        if k == "num":
            return CType("int", 0)
        if k == "id":
            name = node[1]
            for s in reversed(self.scopes):
                sym = s.find(name)
                if sym:
                    return sym.ctype._ptr() if sym.ctype.array is not None \
                        else sym.ctype
            if name in self.globals:
                ct = self.globals[name].ctype
                return ct._ptr() if ct.array is not None else ct
            if name in self.funcs:
                return CType("int", 1)
            if name in BUILTINS:
                return CType("int", 1)
            return None
        if k == "strlit":
            return CType("char", 1)
        if k == "deref":
            t = self.peek_type(node[1])
            if t and (t.depth > 0 or t.array is not None):
                return t.deref()
            return None
        if k == "index":
            t = self.peek_type(node[1])
            if t and (t.depth > 0 or t.array is not None):
                return t.deref()
            return None
        if k == "addr":
            t = self.peek_type(node[1])
            if t:
                return t._ptr()
            return None
        if k == "call":
            if node[1][0] == "id":
                name = node[1][1]
                if name in self.funcs:
                    return CType(self.funcs[name][0], 0)
                if name in BUILTINS:
                    return CType("int", 0) if BUILTINS[name][0] == "void" \
                        else CType(BUILTINS[name][0], 0)
            return None
        if k in ("and", "or", "not"):
            return CType("int", 0)
        return None

    # -- assignment ops / inc-dec ---------------------------------------
    def gen_opassign(self, op, lhs, rhs):
        base = op[:-1]
        lt = self.gen_addr(lhs)
        if lt.is_void():
            self.err("cannot assign to void*")
        scale = 1
        if base in ("+", "-") and lt.depth > 0 and lt.array is None:
            scale = lt.deref().base_size
        self.e("push\th")               # save address
        self.load_hl(lt)                # current value -> HL
        self.e("push\th")               # save current value
        rt = self.gen_expr(rhs)
        self.e("pop\td")                # DE = current value, HL = rhs
        if base == "+":
            if scale == 2:
                self.e("dad\th")         # rhs *= 2 (pointer element)
            self.e("dad\td")            # HL = current + rhs
        elif base == "-":
            if scale == 2:
                self.e("dad\th")         # rhs *= 2 (pointer element)
            self.emit_sub()              # HL = current - rhs
        elif base == "*":
            self.e("xchg")              # HL = current, DE = rhs
            self.e("mov\tb,d")
            self.e("mov\tc,e")
            self.e("call\t_c_mul")
        elif base in ("/", "%"):
            self.e("xchg")              # HL = current, DE = rhs
            self.e("call\t_c_div")
            if base == "%":
                self.e("xchg")          # remainder DE -> HL
        elif base in ("&", "|", "^"):
            self.emit_bitwise({"&": "ana", "|": "ora", "^": "xra"}[base])
        elif base == "<<":
            self.e("xchg")
            self.e("call\t_c_shl")
        elif base == ">>":
            self.e("xchg")
            self.e("call\t_c_shr")
        else:
            self.err("internal: bad op-assign %r" % op)
        self.store_to(lt, addr_on_stack=True)
        return lt

    def gen_incdec(self, kind, lvalue):
        ct = self.gen_addr(lvalue)
        delta = 1 if "inc" in kind else -1
        if ct.depth > 0:
            delta *= ct.deref().base_size
        if ct.base_size == 1 and ct.depth == 0 and ct.array is None:
            # char: single byte in memory
            self.e("mov\ta,m")
            if "post" in kind:
                self.e("mov\te,a")
            if delta > 0:
                self.e("inr\ta")
            else:
                self.e("dcr\ta")
            self.e("mov\tm,a")
            if "post" in kind:
                self.e("mov\tl,e")
                self.e("mvi\th,0")
            else:
                self.e("mov\tl,a")
                self.e("mvi\th,0")
            return ct
        # int / pointer (16-bit slot)
        self.e("push\th")               # save address
        self.load_hl(ct)                # HL = old
        self.e("mov\tb,h")
        self.e("mov\tc,l")              # BC = old
        self.e("xchg")                  # DE = old
        if delta == 1:
            self.e("lxi\th,1")
        elif delta == -1:
            self.e("lxi\th,-1")
        else:
            self.e("lxi\th,%d" % delta)
        self.e("dad\td")                # HL = new
        self.e("mov\td,h")
        self.e("mov\te,l")              # DE = new
        self.e("pop\th")                # HL = address
        self.e("xchg")                  # DE = address, HL = new
        self.e("mov\ta,l")
        self.e("stax\td")
        self.e("inx\td")
        self.e("mov\ta,h")
        self.e("stax\td")               # store new
        if "post" in kind:
            self.e("mov\tl,c")
            self.e("mov\th,b")          # HL = old
        return ct

    # -- calls ----------------------------------------------------------
    def gen_call(self, node):
        _, fn, args = node
        if fn[0] != "id":
            self.err("only direct function calls are supported")
        name = fn[1]
        self.line = fn[2]
        if name in BUILTINS and name not in self.funcs:
            ptypes = BUILTINS[name][1]
        elif name in self.funcs:
            ptypes = self.funcs[name][1]
            self.calls[self.cur_fn].add(name)
        else:
            self.err("call to undeclared function %r" % name)
        if len(args) != len(ptypes):
            self.err("%r expects %d argument(s), got %d" %
                     (name, len(ptypes), len(args)))
        # evaluate args left-to-right into their slots
        for k, (arg, ptype) in enumerate(zip(args, ptypes)):
            at = self.gen_expr(arg, want=ptype)
            if at.is_void():
                self.err("void expression used as argument")
            if name in BUILTINS and name not in self.funcs:
                slot = BUILTIN_SLOTS[name][k]
            else:
                slot = "_c_p_%s_%s" % (name, param_name_of(name, k, self))
            self.e("shld\t" + slot)
        self.e("call\t_c_" + name)
        rt = self.ret_type(name)
        if rt == "void":
            return CType("int", 0)
        return CType(rt, 0)

    # -- data -----------------------------------------------------------
    def gen_data(self):
        # globals first (string-inited pointers add literals to the pool)
        for d in self.decls:
            if d[0] != "globals":
                continue
            for name, ctype, init in d[1]:
                sym = self.globals[name]
                if ctype.array is not None:
                    self.emit_array(sym, ctype, init)
                elif ctype.base_size == 1 and ctype.depth == 0:
                    v = init[1] if init is not None else 0
                    self.data.append("%s:\tdb\t%d" % (sym.label, v & 0xFF))
                else:
                    if init is not None and init[0] == "str":
                        slabel = "_c_str%d" % len(self.strings)
                        self.strings.append((slabel, list(init[1]) + [0]))
                        self.data.append("%s:\tdw\t%s" %
                                         (sym.label, slabel))
                    else:
                        v = init[1] if init is not None else 0
                        self.data.append("%s:\tdw\t%d" %
                                         (sym.label, v & 0xFFFF))
        # string literals
        for label, chars in self.strings:
            self.data.append("%s:\tdb\t%s" %
                             (label, ",".join(str(b) for b in chars)))
        # runtime scratch
        self.data.append("_rt_putchar_i:\tds\t2")
        self.data.append("_rt_puts_s:\tds\t2")
        self.data.append("_rt_printnum_i:\tds\t2")
        self.data.append("_rt_buf:\tds\t132")
        self.data.append("_rt_num:\tds\t7")
        for line in self.data:
            self.raw(line)

    def emit_array(self, sym, ctype, init):
        n = ctype.array
        unit = ctype.base_size
        if init is not None and init[0] == "str":
            vals = list(init[1]) + [0]
            vals = vals[:n] + [0] * max(0, n - len(vals))
            self.data.append("%s:\tdb\t%s" %
                             (sym.label,
                              ",".join(str(v & 0xFF) for v in vals)))
            return
        vals = init[1] if init is not None and init[0] == "arr" else []
        vals = list(vals)[:n] + [0] * max(0, n - len(vals))
        if unit == 1:
            self.data.append("%s:\tdb\t%s" %
                             (sym.label,
                              ",".join(str(v & 0xFF) for v in vals)))
        else:
            self.data.append("%s:\tdw\t%s" %
                             (sym.label,
                              ",".join(str(v & 0xFFFF) for v in vals)))


def param_name_of(name, k, cg):
    """Parameter slot label for user function parameter k."""
    for d in cg.decls:
        if d[0] == "func" and d[2] == name:
            return d[3][k][0]
    raise CcError("internal: no param names for %r" % name)


# =====================================================================
# Recursion check (static frames are not reentrant)
# =====================================================================
def check_recursion(cg):
    """v0 uses static (non-reentrant) frames, so recursion must be
    rejected at compile time, including mutual recursion."""
    graph = cg.calls
    for start in graph:
        stack = [start]
        onpath = {start}
        iters = {start: iter(sorted(graph.get(start, ())))}
        while stack:
            top = stack[-1]
            nxt = next(iters[top], None)
            if nxt is None:
                stack.pop()
                onpath.discard(top)
                continue
            if nxt not in graph:
                continue
            if nxt in onpath:
                cyc = stack[stack.index(nxt):] + [nxt]
                raise CcError("recursion detected: " + " -> ".join(cyc) +
                              " (v0 uses static frames; recursion is "
                              "[TBD v1])")
            stack.append(nxt)
            onpath.add(nxt)
            iters[nxt] = iter(sorted(graph.get(nxt, ())))


# =====================================================================
# Driver
# =====================================================================
DEMO = r"""/* cc80 demo: sieve of Eratosthenes under CP/M 2.2 */
int main() {
    int flags[100];
    int i;
    int j;
    for (i = 0; i < 100; i = i + 1)
        flags[i] = 1;
    for (i = 2; i < 100; i = i + 1)
        if (flags[i])
            for (j = i * i; j < 100; j = j + i)
                flags[j] = 0;
    puts("Primes below 100:\n");
    for (i = 2; i < 100; i = i + 1)
        if (flags[i]) {
            printnum(i);
            putchar(' ');
        }
    putchar('\n');
    return 0;
}
"""


def compile_source(src, origin=0x0100):
    toks = lex(src)
    decls = Parser(toks).translation_unit()
    cg = Codegen(decls)
    text = cg.generate()
    check_recursion(cg)
    header = "; generated by cc80 (MIT; see LICENSES/)\n"
    if origin != 0x0100:
        header += "\torg\t0%Xh\n" % origin
    return header + text


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="cc80: C subset compiler for CPM_Workstation")
    ap.add_argument("source", nargs="?", help="C source file")
    ap.add_argument("-o", "--output",
                    help="output .asm path (default: <src>.asm)")
    ap.add_argument("--origin", default="0100h", help="origin (default 0100h)")
    ap.add_argument("--demo", action="store_true",
                    help="print a demo program and exit")
    args = ap.parse_args(argv)
    if args.demo:
        sys.stdout.write(DEMO)
        return 0
    if not args.source:
        ap.error("a source file is required (or use --demo)")
    with open(args.source) as f:
        src = f.read()
    try:
        origin = int(args.origin.rstrip("h"), 16) if "h" in args.origin \
            else int(args.origin, 0)
        out = compile_source(src, origin)
    except CcError as ex:
        sys.stderr.write("cc80: error: %s\n" % ex)
        return 1
    dest = args.output or (args.source.rsplit(".", 1)[0] + ".asm")
    with open(dest, "w") as f:
        f.write(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
