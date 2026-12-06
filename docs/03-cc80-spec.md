# cc80 — a C compiler for CPM_Workstation

**Status [C]** v0 complete and tested (see `tests/run_all.py::test_cc80`).
Next milestones marked **[TBD]** below.

`tools/cc80.py` is a self-contained, from-scratch cross-compiler for a C
subset, targeting our 8080 machine. It emits asm80 assembly; the usual
pipeline is:

```
cc80.py  -o prog.asm  prog.c      # C -> 8080 asm (asm80 syntax)
asm80.py -o prog.com --origin 0100h prog.asm   # -> CP/M .COM
```

The resulting `.COM` runs under the real DRI CCP in the workstation, and
returns to the `A>` prompt via `jmp 0` (warm boot).

Semantic reference/donor: **GCC** (expression grammar, usual arithmetic
conversions, operator precedence).  cc80 shares no code with GCC; where
any future change takes GCC source verbatim, that portion becomes
GPL-3.0-or-later (see `LICENSES/`).

## The v0 subset

Supported:

* **Types**: `int` (16-bit), `char` (8-bit, unsigned), `void`, pointers
  (`T *`), and 1-D arrays (`T a[N]`), including array parameters
  (`int a[]` → pointer decay).
* **Declarations**: globals with constant initialisers (including
  `char s[] = "..."` / `char *p = "..."`), locals with initialiser
  expressions, multiple declarators per line.
* **Statements**: `if/else`, `while`, `do/while`, `for`, `return`,
  `break`, `continue`, blocks, expression statements.
* **Expressions**: full precedence chain — assignment (`=` and the
  compound ops `+= -= *= /= %= &= |= ^= <<= >>=`), `||`/`&&`
  (short-circuit), bitwise `| ^ &`, equality and relational operators
  (unsigned comparison), shifts (via runtime helpers), `+ - * / %`,
  unary `- ! * & ++ --`, postfix `[]` `()` `++` `--`, string and char
  literals, numeric literals (dec/oct/hex, ≤ 16 bits).
* **Builtins** (below). User functions with `int`/`char`/`void` return
  types and any supported parameter types. Mutual calls allowed;
  **recursion rejected at compile time** (static frames, see below).

Not supported in v0 (**[TBD v1]** unless noted):

* Preprocessor (`#include`, `#define`), `switch`, `struct`/`union`,
  `sizeof`, floating point, `typedef`, function pointers, `unsigned`
  keyword, multi-dimensional arrays, initialiser expressions for
  globals beyond constants, declarations not at the top of a block.
* **Signed comparisons**: `< <= > >= == !=` compare the 16-bit values
  as unsigned. If you need sign, test explicitly.
* Recursion (v0 frames are static; a v1 stack-frame allocator lifts
  this).
* Optimisation of any kind: every expression is naive HL/DE stack code.

An out-of-subset construct is a **compile-time error**, never silent
misbehaviour. Undefined 8080 opcodes are not generated.

## Target model

* Primary value register: **HL** (every expression leaves its value in
  HL). Secondary: DE. Compare: DE (left) vs HL (right), result 0/1 in
  HL.
* Binary operator sequence: evaluate left → `push h` → evaluate right →
  `pop d` → operate. Short-circuit `&&`/`||` jump around the right side.
* `char` is one byte in memory, zero-extended to 16 bits when loaded.
  `int`, pointers and array elements are two bytes, little-endian.

### Calling convention (v0: static frames)

* Each function gets fixed, non-reentrant slots in the data section:
  `_c_p_<fn>_<param>` (2 bytes each) and `_c_l_<fn>_<local>`.
* Arguments are evaluated left-to-right and `shld`'d into the callee's
  parameter slots; then `call _c_<fn>`.
* Return value in HL (`void` functions return whatever is in HL; the
  compiler treats a void call's value as unusable).
* Locals are initialised by straight-line stores at function entry.
* Because frames are static, **recursion is detected and rejected at
  compile time** (including mutual recursion, via an iterative
  cycle search over the call graph).

### Data layout

Emitted program structure:

```
jmp _rt_start          ; entry trampoline
<runtime library>
<function code>
<data: globals, string literals, runtime scratch, frames>
_rt_stack: ds 128
_rt_stack_top:          ; SP starts HERE; pushes go down into the block
end
```

Labels: `_c_<fn>` functions, `_c_g_<var>` globals, `_c_str<n>` string
literals, `_c_p_/_c_l_` argument slots, `_rt_*` runtime, `_c_<hint><n>`
compiler temporaries. `lxi sp,_rt_stack_top` at startup — SP points at
the *top* of the stack block so pushes grow down into it.

## Runtime library

Emitted into every program (a few hundred bytes; a linker is **[TBD
v2]**):

| Builtin | Signature | Implementation |
| --- | --- | --- |
| `putchar(c)` | `void putchar(char)` | BDOS 2 (console out), arg slot `_rt_putchar_i` |
| `getchar()` | `char getchar(void)` | BDOS 1 (console input with echo) |
| `puts(s)` | `void puts(char *)` | copy to `_rt_buf`, append `$`, BDOS 9 |
| `printnum(n)` | `void printnum(int)` | unsigned decimal via repeated `_c_div`, digits into `_rt_num`, BDOS 9 |
| `exit()` | `void exit(void)` | `jmp 0` (CP/M warm boot) |
| `_c_mul` | internal | shift-and-add, 16 iterations, multiplicand scales in DE |
| `_c_div` | internal | restoring shift-subtract; quotient HL, remainder DE; x/0 = 0 |
| `_c_shl` / `_c_shr` | internal | logical shifts, counts ≥ 16 give 0 |

All BDOS access is `CALL 5` with the function in C and args in DE/E.
Note BDOS function 3 is the *reader* device (always `^Z` on this
machine); console input is function 1.

## Testing

* `tests/run_all.py::test_cc80` compiles, assembles, and runs ten C
  programs under the real CCP, asserting output and a clean warm boot
  back to the prompt.
* The runtime helpers (`_c_mul`, `_c_div`, `_c_shl`, `_c_shr`) were
  additionally verified with hundreds of randomised and edge-case
  pairs run directly on the 8080 core.

## Known gotchas

* Relational operators are **unsigned**; `-1` is `0xFFFF`, so
  `x < -1` compares against 65535.
* `char` arrays initialised from strings are NUL-padded/truncated to
  the declared size.
* The `&&`/`||` result is normalised to 0/1; `!x` likewise.
* Frames are static: two functions may call each other, but no cycle
  in the call graph is allowed.

## [TBD] Milestones

* **v1**: preprocessor (`#define`/`#include`), `switch`, signed
  comparisons, `sizeof`, stack-frame allocation (enables recursion and
  reentrancy), 2-D arrays, `unsigned` keyword.
* **v2**: peephole optimiser (redundant `push`/`pop` pairs, constant
  folding, dead-store elimination), separate runtime library with a
  real linker, `printf`-style formatting.
