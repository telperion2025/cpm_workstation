# CPM_Workstation — Design Specification (v1.0, 2026-12-06)

A virtual CP/M 2.2 workstation for creating CP/M 2.2 software: a from-scratch
8080 emulator with 128K RAM, a 5 MB hard disk, and an 80x25 terminal.
House conventions: spec before code; [C]/[S]/[TBD] confidence marks; Python
first; own emulator, own toolchain; ROM/binaries may be committed for
development use (presumed abandonware / licensed — see §8).

## 1. The machine

| Item | Choice |
|---|---|
| CPU | Intel 8080, from-scratch Python core (no Z80 extras; undocumented opcodes = emulation fault) |
| RAM | 128K = two 64K banks, bank 0 common; full-space bank latch at I/O port 0F0h |
| Terminal | 80x25 text console, 2000-byte screen buffer with scroll, hosted by the front-end |
| Floppies | A:, B: — IBM 8" SSSD, 77 trk x 26 sec x 128 B = 256,256 B images, sector skew 6 |
| Hard disk | C: — 5 MB (5,242,880 B = 40,960 x 128 B records), 640 tracks x 64 records, skew 1 |
| OS | Real DRI CP/M 2.2 CCP+BDOS assembled from the Lineo-licensed source (brouhaha/cpm22), custom BIOS |

## 2. Memory map (bank 0)

```
0000h-00FFh  zero page: warm-boot jump, BDOS entry jump, BIOS table
0100h-...    TPA (transient program area), top at CCP base
E400h        CCP   (origin 0E400h)
EC00h        BDOS  (origin 0EC00h)
~F600h       BIOS  (bdos tail equ ($ & 0FF00h)+100h)
FF00h-FFFFh  bank trampoline (copied to bank 1 at boot)
```
TPA = 0000h..E3FFh (~57K). The second 64K bank is a tool arena reached
through banked BIOS calls (§4).

## 3. I/O ports (virtual machine)

| Port | Dir | Function |
|---|---|---|
| E0h | R | CONSTAT — console input status (0 / 0FFh) |
| E1h | R | CONIN — console input byte (consumes) |
| E2h | W | CONOUT — console output byte (BS HT LF CR FF BEL, printable) |
| E3h | R/W | reserved [TBD] key modifiers / console ctl |
| E4h | R | LSTAT — list status (always 0FFh ready) |
| E5h | W | LST — list output byte (captured to file if enabled) |
| D0h | W | disk SELECT (drive 0-15) |
| D1h | W | disk TRACK low ; D2h TRACK high |
| D3h | W | disk SECTOR/record (0-based) |
| D4h | W | disk CMD (1=read, 2=write) |
| D5h | R | disk STATUS (0=ok, 0FFh=error) |
| D6h | R/W | disk DATA — streaming byte during transfer |
| F0h | R/W | bank latch: bit0 selects bank 0/1 (whole 64K space swaps) |
| F1h | R | machine ID byte [TBD value] |
| FFh | W | STOP — out 00h halts cleanly (test harness) |

Console model: the emulator keeps an 80x25 screen buffer; CONOUT handles
backspace, tab (8-col), line feed (with scroll), CR, FF (clear), BEL; no
escape sequences at Tier 1 [TBD Tier 2: ANSI/VT52 subset].

## 4. Banking (128K)

Bank latch at F0h swaps the ENTIRE 64K space. Code that performs the swap
must exist at identical addresses in both banks: the top page
(FF00h-FFFFh) holds a trampoline (bank-call stub + jump vectors), copied
from bank 0 into bank 1 at boot. BIOS extras (beyond the 17 standard
entries):

| # | Name | Function |
|---|---|---|
| 17 | BNKCAL | B=bank, HL=address → call there, return with bank 0 restored |
| 18 | BNKCPY | copy HL..HL+BC from bank DE(0/1) to the other bank at DE as well [TBD exact ABI] |
| 19 | BNKGET | A=current bank |

Tier 1 delivers the trampoline + BNKGET; BNKCAL/BNKCPY follow the first
boot gate [C].

## 5. Disk geometries and DPBs

**Floppy A:/B:** (IBM 8" SSSD): SPT=26, BSH=3, BLM=7, EXM=0, DSM=242,
DRM=63, AL0=0C0h, AL1=0, CKS=16, OFF=0; 256,256-byte image, skew 6.
**Hard disk C:** SPT=64, BSH=4, BLM=15, EXM=1, DSM=1279, DRM=1023,
AL0=0C0h, AL1=0, CKS=0 (fixed), OFF=0; 5,242,880-byte image, skew 1.
512-byte directory entries: 4/record; 8" floppy has 64 entries, HD 1024.
Sector numbering in BIOS calls is 0-based (DRI physical-sector style).

## 6. Toolchain and build

- `tools/asm80.py` — own two-pass 8080 cross-assembler (AS-syntax subset
  actually used by the DRI sources: labels, EQU, ORG, IF/IFDEF/ELSE/ENDIF,
  DB/DW/DS, expressions with + - * / & | ~ ( ), `$`, Intel hex constants
  (0FFFFh), character constants, double-quoted strings). [C: verified
  against source census 2026-12-06]
- `assets/ccp.asm`, `assets/bdos.asm` — Eric Smith's Lineo-licensed
  reformat of the original DRI sources (brouhaha/cpm22), verified by him
  byte-exact vs real CP/M 2.2 disks (minus serial numbers).
- `assets/bios.asm` — our custom BIOS for this machine.
- `tools/build.py` — assemble CCP/BDOS/BIOS, synthesise the zero page,
  emit `assets/cpm_sys.bin` (bank-0 image 0E400h-0FFFFh) + trampoline.

## 7. Emulator package layout

```
cpmw/i8080.py        8080 core (from scratch)
cpmw/memory.py       128K RAM: two banks + latch
cpmw/console.py      80x25 screen model
cpmw/disks.py        disk images: A/B floppies, C hard disk, status/data port protocol
cpmw/machine.py      bus, ports, boot, step/run, keyboard injection
cpmw/headless.py     run to prompt, script input (test harness)
ui/tk_frontend.py    tkinter front-end: 80x25 screen, file import/export, disk paths
tools/asm80.py       cross-assembler
tools/build.py       system build
tools/cpmfs.py       host-side CP/M filesystem for images (put/get/dir)
tests/               run_all.py + suites
```

## 8. Licensing / ROM-and-image policy

CP/M 2.2 source and binaries: special license by Lineo, Inc. (updated
2022-07-07, per the Unofficial CP/M Web Site) — original CP/M binaries and
source are distributable; the brouhaha/cpm22 repository carries that
licence text, mirrored in `assets/LICENSE.cpm22.txt` with credit. Our own
code: MIT. Images of DRI origin committed for development/test use only.

## 9. Milestones

- M0: spec + repo + source assets. **Gate: pushed.**
- M1: asm80.py assembles CCP+BDOS (byte sizes vs AS-verified listings
  compared on size ranges; exact AS list unavailable in sandbox
  [TBD: byte-exactness vs a reference assembly]). Gate: builds clean.
- M2: i8080 core with conformance suite. Gate: suite green.
- M3: machine + disks + custom BIOS; boot to `A>` CCP banner.
- M4: acceptance: DIR/TYPE/ERA work on A: and C:; host cpmfs put/get;
  a test .COM assembled with asm80 runs under CCP.
- M5: banked RAM trampoline + BNKGET.
- M6: tkinter front-end (80x25, keyboard, pause, disk import/export).
- M7: polish: STAT, PIP-style host tools, docs.

## 10. Confidence marks

[C] confirmed against source/document; [S] from secondary knowledge;
[TBD] open. Initial marks are [C] only where verified in this session.
