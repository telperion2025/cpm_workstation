# CPM_Workstation

A virtual CP/M 2.2 workstation for creating CP/M 2.2 software: a from-scratch
8080 emulator in Python with 128K banked RAM, a 5 MB hard disk, and an 80x25
terminal, running the real Digital Research CP/M 2.2 CCP+BDOS (assembled from
the Lineo-licensed DRI source) on a custom BIOS.

Part of the Pre-1990 Emulation Campaign (telperion2025/Pre1990_computer_history).

## Status
Complete through M6 (2026-12-06): boots the real DRI CP/M 2.2 to `A>` with
no BDOS errors; DIR/TYPE/ERA/SAVE work on A:, B: and the 5MB C:; programs
cross-assembled with our own asm80 run under CCP; all four banked-RAM BIOS
calls (BNKCAL/BNKCPY/BNKGET/BNKCPYR) work via the trampoline; 30/30 tests
green (`python3 tests/run_all.py`). Milestone M7 (STAT, PIP, polish) open.

## Quick start
```sh
python3 tools/build.py          # assemble CCP+BDOS+BIOS -> assets/cpm_sys.bin
python3 tests/run_all.py        # full test gate (builds images at test time)
python3 ui/tk_frontend.py       # 80x25 tkinter front-end (auto-formats ./disks)
python3 tools/cpmfs.py disks/a.img put HELLO.COM hello.com   # host -> CP/M
```
Binaries (system image, disk images, .COM files) are not committed; build
them locally with the commands above.

## Layout
- cpmw/ — emulator package (8080 core, memory, console, disks, machine)
- ui/tk_frontend.py — tkinter front-end (80x25)
- tools/asm80.py — own 8080 cross-assembler (AS-syntax subset)
- tools/build.py — assemble CCP/BDOS/BIOS into the system image
- tools/cpmfs.py — host-side CP/M filesystem (put/get/dir on images)
- tests/ — suites; python3 tests/run_all.py
- assets/ — DRI sources (Lineo licence), our BIOS, built system image

## Licence
Own code: MIT. CP/M 2.2 source/binaries: special license by Lineo, Inc.
(see assets/LICENSE.cpm22.txt), mirrored from brouhaha/cpm22.