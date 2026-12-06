# CPM_Workstation — Design Specification (v1.0, 2026-12-06)

A virtual CP/M 2.2 workstation for creating CP/M 2.2 software: a from-scratch
8080 emulator with 128K RAM, a 5 MB hard disk, and an 80x25 terminal.
House conventions: spec before code; [C]/[S]/[TBD] confidence marks; Python
first; own emulator, own toolchain; ROM/binaries may be committed for
development use (presumed abandonware / licensed — see §8).

## 1. The machine

| Item | Choice |
|---|---|
| CPU | Intel 8080, from-scratch Python core (no Z80 extras; undocumented opcodes = fault + NOP count) |
| RAM | 128K = two 64K banks, bank 0 common; full-space bank latch at I/O port 0F0h |
| Terminal | 80x25 text console, 2000-byte screen buffer with scroll, hosted by the front-end |
| Floppies | A:, B: — IBM 8" SSSD, 77 trk x 26 sec x 128 B = 256,256 B images, no skew (virtual disk) |
| Hard disk | C: — 5 MB (5,242,880 B), 640 tracks x 64 sectors x 128 B, no skew |
| OS | Real DRI CP/M 2.2 CCP+BDOS assembled from the Lineo-licensed source (brouhaha/cpm22), custom BIOS |

## 2. Memory map (bank 0)

```
0000h-00FFh  zero page: warm-boot jump (0), BDOS entry jump (5)
0100h-...    TPA (transient program area)
E000h        CCP   (2034 bytes)
E800h        BDOS  (3566 bytes, entry at E806h, usrcode @ EB41h)
F600h        BIOS  (our custom BIOS, fills to FFFFh)
FF00h-FFFFh  bank trampoline (copied to bank 1 at boot)
```
TPA = 0000h..DFFFh (56K). The second 64K bank is a tool arena reached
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
| F0h | R/W | bank latch: write 0/1 selects bank (whole 64K space swaps); read = current bank |
| F2h | W | bank TOGGLE: any value flips the latch (see §4) |
| F1h | R | machine ID byte [TBD value] |
| FFh | W | STOP — out 00h halts cleanly (test harness) |

Console model: the emulator keeps an 80x25 screen buffer; CONOUT handles
backspace, tab (8-col), line feed (with scroll), CR, FF (clear), BEL; no
escape sequences at Tier 1 [TBD Tier 2: ANSI/VT52 subset].

## 4. Banking (128K)

The bank latch at F0h swaps the ENTIRE 64K space, so there is no common
memory: REGISTERS are the only state that survives a switch, and any code
that executes across a switch must sit at identical addresses in both
banks. The top page (FF00h-FFFFh) is that trampoline, copied from bank 0
into bank 1 at boot:

```
FF00h  BNKCAL core      FF22h BNKCPY core    FF31h BNKCPYR core
FF40h  scratch (4 B)    FF48h..FF7Fh stack (top at FF7Fh, grows down)
FF80h-FFFFh staging buffer (reserved)
```

Port F2h TOGGLES the bank latch on any out: this is what makes per-byte
cross-bank copies possible (the byte rides in A while `out 0F2h` needs no
operand value). BIOS extras (beyond the 17 standard entries):

| # | Name | Function |
|---|---|---|
| 17 | BNKCAL | HL=entry in bank 1 → call it; A=result; bank 0 and the caller's stack restored. The called routine is entered with SP=FF7Fh and must return with RET (stack balanced). |
| 18 | BNKCPY | HL=src in bank 1, DE=dst in bank 0, BC=count → copy (no length limit; count 0 = no-op). |
| 19 | BNKGET | A=current bank (0/1) |
| 20 | BNKCPYR | HL=src in bank 0, DE=dst in bank 1, BC=count → copy |

All four are implemented and exercised by tests/bnktest.com [C 2026-12-06].

## 5. Disk geometries and DPBs

**Floppy A:/B:** (IBM 8" SSSD): SPT=26, BSH=3, BLM=7, EXM=0, DSM=249,
DRM=63, AL0=0C0h, AL1=0, CKS=16, OFF=0; 256,256-byte image; 250 x 1KB
allocation blocks; 64 directory entries in blocks 0-1.

**Hard disk C:** SPT=64, BSH=4, BLM=15, EXM=0, DSM=2559, DRM=1023,
AL0=0C0h, AL1=0, CKS=0 (fixed disk), OFF=0; 5,242,880-byte image;
2560 x 2KB blocks; 1024 directory entries in blocks 0-15.

Sector numbering at the disk port (D3h) is 1-based physical (1..SPT):
BDOS passes 0-based logical sectors to the BIOS SECTRAN, which returns
logical+1 (identity skew). Allocation vectors: 32 B per floppy drive,
320 B for the hard disk (must be (DSM+1)/8 — undersizing corrupts the
DPH table [C: found the hard way 2026-12-06]).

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
- `tools/build.py` — assemble CCP/BDOS/BIOS, emit `assets/cpm_sys.bin`
  (bank-0 image 0E000h-0FFFFh, 8192 bytes).

## 7. Emulator package layout

```
cpmw/i8080.py        8080 core (from scratch)
cpmw/console.py      80x25 screen model
cpmw/disks.py        disk images: A/B floppies, C hard disk, status/data port protocol
cpmw/machine.py      bus, ports, boot, step/run, keyboard injection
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

- M0: spec + repo + source assets. **Done** (commit 27eba71).
- M1: asm80.py assembles CCP+BDOS. **Done** — 2034/3566 bytes, expected sizes.
- M2: i8080 core. **Done** — incl. SUB/SUI/SBB write-back and CMP preserve.
- M3: machine + disks + custom BIOS; boot to `A>`. **Done** — clean boot,
  ~26k instructions, no BDOS errors.
- M4: acceptance — DIR/TYPE/ERA/SAVE on A: and C:, cpmfs put/get, HELLO.COM
  runs under CCP. **Done** (tests/run_all.py: 30/30 green).
- M5: banked RAM: BNKCAL/BNKCPY/BNKGET/BNKCPYR via trampoline + F2h toggle.
  **Done** — BNKTEST.COM passes under CCP.
- M6: tkinter front-end. **Done** (headless-verified; needs a display).
- M7: polish (STAT, PIP, Tier-2 console escapes, machine-ID formalisation).
  **Open.**

Binary artefacts (cpm_sys.bin, disk images, .COM files) are NOT committed;
the connector mangles binaries. Build with `python3 tools/build.py`,
run tests with `python3 tests/run_all.py`.

## 10. Confidence marks

[C] confirmed against source/document; [S] from secondary knowledge;
[TBD] open. Initial marks are [C] only where verified in this session.