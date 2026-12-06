# CPM_Workstation

A virtual CP/M 2.2 workstation for creating CP/M 2.2 software: a from-scratch
8080 emulator in Python with 128K banked RAM, a 5 MB hard disk, and an 80x25
terminal, running the real Digital Research CP/M 2.2 CCP+BDOS (assembled from
the Lineo-licensed DRI source) on a custom BIOS.

Part of the Pre-1990 Emulation Campaign (telperion2025/Pre1990_computer_history).

## Status
- M0: design spec (docs/02-spec.md), DRI sources staged. In progress.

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
