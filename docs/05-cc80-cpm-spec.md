# 05 â CC80: the CP/M-resident C compiler

CC80.COM is a Small-C-subset compiler that runs under CP/M 2.2 on the
CPM_Workstation machine and emits working `.COM` executables directly
(no assembler step: machine code is emitted into an output buffer).
It is the CP/M port of the host-side `tools/cc80.py` (see
`docs/03-cc80-spec.md` for the language's design); this document
covers only what differs on CP/M.

## Build

- `tools/cc80cpm.asm` â the compiler itself (assembled by `asm80` to
  `CC80.COM`, origin 0100h).
- `tools/cc80rt.asm` â the runtime blob, assembled at origin **0103h**
  by `tools/cc80gen.py` and stamped into `tools/cc80cpm.asm` between
  the RUNTIME BLOB markers. Never edit the marked section by hand:
  run `python3 tools/cc80gen.py` to refresh it.

## Usage

```
A> CC80 HELLO.C        ; reads HELLO.C, writes HELLO.COM
```

The source is read through a standard FCB (BDOS 15/20; EOF is ^Z or
NUL â CP/M pads the final record). The output image is written with
BDOS 22 (make), 26 (set DMA), 21 (write), 16 (close).

## Language subset

Identical to host cc80 v0 with one relaxation and no additions:

- types: `int` (16-bit), `char` (8-bit storage, 8-bit value)
- globals and locals, scalar and one-dimensional arrays
- functions with by-value parameters, `return`, `break`, `continue`
- `if`/`else`, `while`, `for`, statement blocks
- operators: `= += -= *= /= %=` (not: `<<= >>= &= |= ^=`),
  `+ - * / % << >>`, unary `-`, `++`/`--` (statement and expression
  position),
  comparisons `< <= > >= == !=`, `&& || !`, indexing, calls
- builtins: `putchar(c)`, `getchar()`, `puts(s)`, `printnum(n)`,
  `exit()`
- char literals `'x'` and escapes `'\n' '\\' '\''` inside both char
  literals and strings; comments `/* ... */`
- **relaxation:** integer literals may exceed 255; a literal is
  truncated to 16 bits (`40000` works, as `cmp.c` requires)

## Generated program layout

`image[i]` corresponds to load address `0100h + i`.

```
0100h  jmp _start               (3 bytes)
0103h  runtime blob (from cc80rt.asm; RT_* labels)
       _start:  lxi sp,<stack top> / call main / jmp 0
       main body, then all other functions
       data: globals, string literals
       <stack: last 128 bytes of the image>
```

## Runtime ABI (generated code)

- Arguments are word-stored into the named RT cells, then the RT
  routine is called: `putchar` â `RT_PUTCHAR_I` + `call RT_PUTCHAR`,
  `puts` â `RT_PUTS_S` + `call RT_PUTS`, `printnum` â
  `RT_PRINTNUM_I` + `call RT_PRINTNUM`. `getchar` returns its char in
  HL (0x1A at CP/M EOF). `exit` is `call RT_EXIT` (warm boot).
- Binary arithmetic: left operand in DE, right operand in HL, result
  in HL; `RT_MUL RT_DIV RT_MOD RT_SHL RT_SHR`.
- Comparisons `RT_LT RT_LE RT_GT RT_GE RT_EQ RT_NE` return 1/0 in HL.
  **All comparisons are unsigned 16-bit** (house cc80 semantics:
  `cmp.c` requires `500 < 40000` to be true; there is no signed type
  in the subset).
- Expression values live in HL at run time. Assignment evaluates its
  left side's address, pushes it, evaluates the right side, pops DE
  and stores by width (int: 2 bytes, char: 1).

## Deviations from the host cc80

- No preprocessor, no `#`-anything.
- Function count, symbol count and string pool are bounded by the
  fixed tables (SYMTAB 160 entries, REFTAB 250 refs); exceeding a
  bound is a compile-time error message, not silent corruption.
- The compiler is a one-pass emitter like the host: no intermediate
  representation, straight machine-code emission with a reference
  table for back-patching.

## Testing

`tests/cc80cpm_bare.py` assembles CC80.COM, then for each of the
programs in `tests/cc80/*.c`: loads the source into a flat memory,
runs the compiler on the bare-8080 harness (BDOS stub at 5), captures
the emitted `.COM` image, and re-runs that image in a fresh harness,
comparing console output byte-for-byte against the expected result.
