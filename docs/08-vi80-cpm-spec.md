# 08 — VI80: the CP/M-resident vi-flavoured modal editor

VI80.COM is a **vi-flavoured modal full-screen text editor** resident on
CP/M 2.2, written from scratch in 8080 assembly (`tools/vicp.asm`),
mirroring the architecture conventions of the project's other resident
tools (CC80, BAS80, PAS80, NANO80): direct BDOS I/O, FCB-based file
access, warm boot to `A>` on exit. It shares the NANO80 buffer engine
conventions (LF-separated lines, CRLF + `^Z` pad on save) but is a
separate, independently written program.

## Licensing: vi as semantic reference only

The original vi is BSD-licensed PDP-11 C. Even though the BSD licence
is permissive, PDP-11 C cannot run on an 8080 under CP/M, and no vi
source is included in or derived into this project. VI80 is therefore a
**clean-room implementation**: the modal command/insert concept, the
motion commands, the pending-operator forms (`dd`, `dw`, `d$`), the
`~` end-of-buffer markers, the ex-style colon prompts and ZZ follow
vi's documented behaviour as *semantic reference*, exactly as GCC is
reference for cc80 and nano for NANO80 (see `LICENSES/README.md`).

## Build and usage

```sh
python3 tools/asm80.py -o VI80.COM --origin 0100h tools/vicp.asm
python3 tools/cpmfs.py disks/a.img put VI80.COM VI80.COM
```

```
A> VI80 LETTER.TXT     ; edit LETTER.TXT
A> VI80                ; new empty buffer, name asked at :w time
```

## Screen layout (vi-style, adapted)

```
rows 1-23  text window (23 lines, viewport scrolls);
           '~' marks lines past the buffer end (vi convention)
row 24     prompt/message line: ':' and '/' prompts echo here,
           "Wrote n lines", "Pattern not found", ...
row 25     status: VI80 NAME.TXT [Modified] line L, col C COMMAND|INSERT
```

Tier-2 console escapes (added with NANO80) provide cursor
positioning; a full repaint follows every command.

## Modes

- **COMMAND**: keys are commands (below). Unknown keys are ignored.
- **INSERT**: printable chars insert at the cursor, `Enter` splits,
  `BS`/`DEL` delete left, `TAB` inserts 8-column tab, arrows move;
  `ESC` returns to command mode (the cursor clamps onto the last
  character typed, vi-style).

Input arrives over BDOS 6 direct console I/O. `ESC [ A/B/C/D` are
translated to arrow keys; **a lone ESC consumes one following
character** to test for the CSI introducer and pushes it back when it
is not `[` — a CP/M console has no keypress timing, so the classic
"ESC alone vs ESC [ sequence" disambiguation cannot be done perfectly.

## Command set (vi bindings, adapted)

- **motions**: `h j k l` + ANSI arrows; `0`/`^` line start, `$` line
  end (cursor clamped onto the last character); `w`/`W`/`b`/`B`/`e`/`E`
  class-based word motions; `G` end of buffer; `^F`/`^B` page
  (23 lines); `^D`/`^U` half page (11); `Enter`/`LF` = down + `^`
- **editing**: `x` delete under cursor (clamps at EOL), `X` delete
  left; `d` is a pending operator: `dd` line, `dw` word, `d$` to end
  of line; `D` = `d$`; `C`/`S`/`s` change to end of line / line /
  char; `r` replace one char (Enter splits); `J` join lines (drops
  the leading blanks of the joined line)
- **kill/put**: all deletions fill the 4 KB cut buffer (replacing it);
  `p`/`P` put after/before the cursor, line-wise if the cut ended in
  LF, character-wise otherwise
- **undo**: `u` restores a single-level snapshot taken before every
  change (CP/M memory budget allows only one)
- **search**: `/pat` `Enter` forward, case-sensitive (vi default),
  from the cursor, wraps once; `n` next, `N` backward
- **insert entry**: `i`/`I`, `a`/`A`, `o`/`O` all snapshot first
- **ex-style**: `:w` (asks for a name if the buffer has none),
  `:w NAME`, `:q` (refuses if modified: "No write since last change"),
  `:q!`, `:wq`, `:x`; `ZZ` = `:wq` (refuses if no name); unknown
  colon commands get "Not an editor command"
- **info**: `^G` shows the cursor position; the status line always
  shows line/col and mode

### Deviations from vi (required by context)

- 16-bit TPA world: one 16 KB text buffer, one 4 KB cut buffer, a 4 KB
  single-level undo snapshot; no named registers, no marks, no counts
  (vi's `3dd` style); no `:` ranges or ex command set beyond w/q/x
- CP/M text convention: lines stored LF-separated internally, written
  CRLF with a final `^Z` flush pad; CRs stripped on load
- no line wrapping: long lines display truncated; no visual mode, no
  `.` repeat, no regex search (plain case-sensitive substring), no
  `:s` substitute, no multiple windows
- the lone-ESC CSI probe (above): an ESC immediately followed by
  another key is safe (the key is pushed back), but a lone ESC as the
  *very last* input before CP/M returns is consumed by the probe
- 8.3 filenames from the FCB; the extension defaults to `.TXT` when a
  name is typed without one at the `:w` prompt (CP/M convention)

## Memory layout

```
0100h  jmp START; editor code and RAM cells (~EOF 01840h)
03000h undo snapshot (4 KB)
07000h cut buffer (4 KB)
09000h text buffer (16 KB, TXTLEN bytes used, max 3F00h)
0DC00h stack (downward; BDOS starts at 0E800h)
```

I/O: BDOS 2 (console out), BDOS 6 (direct console I/O — unechoed
input, so the editor paints its own echo), BDOS 9 (strings),
BDOS 15/20/16 (read), 22/26/21/16 (write), warm boot `jmp 0` on exit.

## Tests

`python3 tests/vi_bare.py` — bare-8080 harness (the NANO80 harness
pattern): 35 cases covering new-file status, insert/ESC/clamp, x/X,
dd/dw/d$, D/C/S/s, r, J, u, p/P, word motions, 0/$/^, G, paging,
search (found/wrap/not found/cancel), :w/:q/:q!/:wq/ZZ/unknown,
save round-trip through the emulated FCB, arrows, TAB, modified flag
and ^G position. Folded into `tests/run_all.py` as `test_vi`.