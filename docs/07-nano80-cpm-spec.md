# 07 — NANO80: the CP/M-resident Nano-flavoured editor

NANO80.COM is a Free-Pascal-flavoured... no: a **Nano-flavoured full-screen
text editor** resident on CP/M 2.2, written from scratch in 8080 assembly
(`tools/nanocpm.asm`), mirroring the architecture conventions of the
project's other resident tools (CC80, BAS80, PAS80): direct BDOS I/O,
FCB-based file access, warm boot to `A>` on exit.

## Licensing: Nano as semantic reference only

GNU nano is GPL-3.0-or-later C (ncurses, POSIX). Its code **cannot be
used verbatim** here: it would both GPL this MIT-licensed repo (see
`LICENSES/README.md`, the GCC precedent) and not run on an 8080 under
CP/M in any case. NANO80 is therefore a **clean-room implementation**:
the user interaction — key bindings, the title/status/shortcut bar
layout, cut/paste buffer semantics, where-is search, the
"Save modified buffer?" exit prompt — follows nano's documented
behaviour as *semantic reference*, exactly as GCC is reference for
cc80. No nano source is included in or derived into this project.

## Tier-2 console escapes (machine change, part of M7)

The console model (`cpmw/console.py`) previously ignored ESC. A
full-screen editor needs cursor addressing, so NANO80's first act is
the roadmap's Tier-2 escape subset (VT100-style, minimal):

| sequence         | effect                                    |
|------------------|-------------------------------------------|
| `ESC [ r ; c H` | position cursor (1-based; defaults 1)     |
| `ESC [ K`        | erase cursor to end of line              |
| `ESC [ J`        | erase cursor to end of screen             |
| `ESC [ 2 J`     | clear screen, home cursor                 |
| `ESC [ n A/B/C/D` | cursor up / down / left / right (n=1)   |

Unknown sequences are consumed and ignored (as before). The tkinter
front-end renders `Console.screen`, so escapes display there for free.

## Build and usage

```sh
python3 tools/asm80.py -o NANO80.COM --origin 0100h tools/nanocpm.asm
python3 tools/cpmfs.py disks/a.img put NANO80.COM NANO80.COM
```

```
A> NANO80 LETTER.TXT     ; edit LETTER.TXT
A> NANO80                ; new empty buffer, name asked at save time
```

## Screen layout (nano-style, adapted)

```
row 1      title bar:  NANO80 1.0  File: NAME [Modified]      line L,col C
rows 2-22  text window (21 lines, viewport scrolls)
row 23     ^X exit ^O save ^K cut ^U paste ^W where ^G help
row 24     ^F/^B prev/next char  ^P/^N prev/next line  ^Y/^V page
row 25     status bar: messages and prompts
```

The cursor's hardware position marks the editing point (Tier-2
positioning); a full repaint follows every command.

## Command set (nano bindings)

- **cursor**: arrows (`ESC [ A/B/C/D` over the input stream) and the
  CP/M-safe ctrl equivalents `^F ^B ^P ^N`; `^A`/`^E` line start/end;
  `^Y`/`^V` previous/next page; cursor clamped to the line end
  (nano's "smooth" convention of keeping the goal column is simplified:
  the column resets on vertical moves)
- **editing**: printable chars insert at the cursor; `Enter` splits the
  line; `BS`/`DEL` (08h, 7Fh) deletes left; `^D` deletes right; `TAB`
  inserts 8-column tab
- **kill/paste**: `^K` cuts the current line to the cut buffer
  (repeated cuts append, nano-style); `^U` pastes (uncuts) the whole
  cut buffer at the cursor
- **search**: `^W` "Search:" prompt, forward only, case-insensitive
  (nano's default is case-sensitive with toggle; we take the CP/M-era
  convention), wraps at end ("Not found" status otherwise)
- **file**: `^O` write out (prompts for the name if the buffer has
  none; `Enter` confirms, `^C`/ESC cancels); `^X` exit — if modified,
  nano's "Save modified buffer? (Y/N/ESC)" prompt first
- **info**: `^C` shows the cursor position in the status bar; `^G`
  one help screen (any key returns)

### Deviations from nano (required by context)

- 16-bit TPA world: one text buffer (16 KB max), one cut buffer
  (2 KB); no multiple buffers/files
- CP/M text convention: lines stored LF-separated internally, written
  CRLF with a final `^Z` flush pad; CRs stripped on load
- no line wrapping: lines longer than 80 columns are displayed
  truncated (nano wraps); line length limit 255
- no undo, no justify/spell/mouse/regex search/replace, no syntax
  colouring; single case-insensitive forward search
- `^S`/`^Q` are not intercepted (CP/M CCP/BDOS flow control, left free)
- 8.3 filenames from the FCB; the extension defaults to `.TXT` when a
  name is typed without one at a prompt (CP/M convention)

## Memory layout

```
0100h  jmp START; editor code and RAM cells (~EOF 03000h)
08000h cut buffer (2 KB)
09000h text buffer (16 KB, TXTLEN bytes used)
0DC00h stack (downward; BDOS starts at 0E800h)
```

I/O: BDOS 2 (console out), BDOS 6 (direct console I/O — unechoed
input, so the editor paints its own echo), BDOS 9 (strings),
BDOS 15/20/16 (read), 22/26/21/16 (write), warm boot `jmp 0` on exit.

## Tests

`python3 tests/nanocpm_bare.py` — bare-8080 harness (the PAS80
harness pattern) plus a direct unit check of the Tier-2 console
escapes. The battery decodes the editor's console output through the
real `cpmw.console.Console` and asserts on the rendered screen and
cursor: open/edit/cut/paste/save round-trip (file bytes re-read from
the emulated FCB), search, scrolling, exit prompt, and the escape
subset. Folded into `tests/run_all.py` as `test_nano`.
