# 06 — PAS80: the CP/M-resident Pascal compiler

PAS80.COM is a Free-Pascal-flavoured Pascal compiler that runs under
CP/M 2.2 on the CPM_Workstation machine and emits working `.COM`
executables directly (no assembler step: machine code is emitted into
an output buffer in one pass, exactly like CC80.COM). It shares CC80's
architecture: FCB source read via BDOS 15/20, runtime blob stamped at
image offset 3, direct machine-code emission, back-patch symbol
references (`REFSYM`), a `MAIN` symbol for the program body, and
output written via BDOS 22/26/21/16.

## Build

- `tools/pascalcpm.asm` — the compiler itself (assembled by `asm80` to
  `PAS80.COM`, origin 0100h).
- `tools/pascalrt.asm` — the runtime blob, assembled at origin **0103h**
  by `tools/pascalgen.py` and stamped into `tools/pascalcpm.asm` between
  the RUNTIME BLOB markers. Never edit the marked section by hand:
  run `python3 tools/pascalgen.py` to refresh it.

```sh
python3 tools/asm80.py -o PAS80.COM --origin 0100h tools/pascalcpm.asm
python3 tools/cpmfs.py disks/a.img put PAS80.COM PAS80.COM
```

## Usage

```
A> PAS80 HELLO.PAS     ; reads HELLO.PAS, writes HELLO.COM
```

## Language subset

The flavour is Free Pascal (as against the ISO/standard Pascal that
Turbo Pascal followed), but the subset is small and the arithmetic is
integer-only, in keeping with the workstation's 16-bit house style:

- types: `integer` (16-bit signed), `boolean` (prints as 0/1),
  `char` (8-bit); no reals, no strings-as-type (string literals only)
- `program NAME;` header; `const`, `var`, `procedure`, `function`
  sections; `begin`/`end.` blocks
- 1-D static arrays `array[low..high] of integer|char`, bounds checked
  at no point (CP/M spirit); no array parameters
- statements: assignment, `write`/`writeln` (ints, chars, string
  literals, comma-separated), `read`/`readln`, `if/then/else`,
  `while/do`, `repeat/until`, `for ... to/downto` (limit evaluated
  once, before the loop)
- procedures and functions with by-value parameters; function results
  via the FPC-style `Result` variable; static frames (no recursion
  safety net), no nested routines
- comments: `{ ... }` (nested) and `(* ... *)` (single level)

### Deviations from Free Pascal (required by context)

- **16-bit signed integer arithmetic only** — no real/float type at
  all; `/` and `mod` are signed 16-bit (runtime `RT_DIV`/`RT_MOD`)
- comparisons are signed (`RT_LT/LE/GT/GE`), unlike CC80's unsigned
  C semantics
- `Result` (FPC extension) is the only way to return a function
  value; the ISO `funcname := expr` form is not supported
- boolean values print as `0`/`1` (FPC prints `TRUE`/`FALSE`)
- identifiers: case-insensitive, significant to 8 characters
  (following CP/M FCB and CC80 conventions); all keywords are
  reserved, and 8-char keywords truncate (`PROCEDURE` matches as
  `PROCEDUR`)
- program names must not collide with keywords (the battery renames
  `read.pas` to `program ReadIn`, etc.)
- static frames, no recursion; no `goto`, `case`, records, sets,
  pointers, or file variables

## Generated program layout

```
0100h  jmp _start               (3 bytes)
0103h  runtime blob (from pascalrt.asm; RT_* labels)
       _start:  lxi sp,<stack top> / call MAIN / jmp 0
       MAIN body, then procedure/function bodies
       data: globals and arrays (DATAB), string-literal pool
```

Runtime entry points (blob addresses, assembled at 0103h):
`RT_PUTCHAR` 010Bh, `RT_PUTS` 114h, `RT_PRINTNUM` 0132h,
`RT_GETCHAR`, `RT_EXIT`, `RT_MUL/RT_DIV/RT_MOD` 178h+, signed
compares `RT_LT` 01E5h / `RT_LE` 01FAh / `RT_GT` 0212h /
`RT_GE` 022Ah, `RT_EQ/RT_NE`. Console arguments are staged through
the indirection cells at 0103h (char), 0105h (string ptr),
0107h (int).

## Battery

`python3 tests/pascalcpm_bare.py` — bare-8080 harness, 22 programs
in `tests/pascal/`: arithmetic, arrays, chars, comments, const,
echo (keyboard), for (to/downto/evaluated limit), functions
(`Result`), if/else, logic, signed comparisons, procedures, read,
repeat, sieve of Eratosthenes, string writes, while. Also run by
`tests/run_all.py` as `test_pascal`.
