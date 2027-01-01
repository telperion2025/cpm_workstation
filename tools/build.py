#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""build.py — build the CPM_Workstation CP/M 2.2 system image.

Assembles the real DRI CCP+BDOS (assets/ccp.asm, assets/bdos.asm, Lineo
licence) and our BIOS (assets/bios.asm) with tools/asm80.py, then emits
assets/cpm_sys.bin — the bank-0 system image for 0xE000..0xFFFF.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "cpmw"))

from asm80 import Assembler  # noqa: E402

CCP_BASE = 0xE000
BDOS_BASE = 0xE800


def build(verbose=True):
    ccp = Assembler({"origin": CCP_BASE}).assemble(
        os.path.join(ROOT, "assets", "ccp.asm"), CCP_BASE)
    bdos = Assembler({"origin": BDOS_BASE}).assemble(
        os.path.join(ROOT, "assets", "bdos.asm"), BDOS_BASE)

    bios_base = bdos.symbol("bios")
    if bios_base is None or bios_base < BDOS_BASE:
        raise SystemExit("BDOS 'bios' equ not found (%r)" % bios_base)
    usrcode = bdos.symbol("usrcode")
    if usrcode is None:
        raise SystemExit("BDOS 'usrcode' symbol not found")

    bios = Assembler({
        "origin": bios_base,
        "ccpbase": CCP_BASE,
        "bdosentry": BDOS_BASE + 6,
        "usrcode": usrcode,
    }).assemble(os.path.join(ROOT, "assets", "bios.asm"), bios_base)

    ccp_img = ccp.flat()[1]
    bdos_img = bdos.flat()[1]
    bios_img = bios.flat()[1]

    image = bytearray(0x10000 - CCP_BASE)
    image[0:len(ccp_img)] = ccp_img
    image[BDOS_BASE - CCP_BASE:BDOS_BASE - CCP_BASE + len(bdos_img)] = bdos_img
    image[bios_base - CCP_BASE:bios_base - CCP_BASE + len(bios_img)] = bios_img
    assert len(bios_img) == 0x10000 - bios_base, \
        "BIOS image must reach 0xFFFF (has %d bytes, expected %d)" % (
            len(bios_img), 0x10000 - bios_base)

    out = os.path.join(ROOT, "assets", "cpm_sys.bin")
    with open(out, "wb") as f:
        f.write(image)

    info = dict(ccp_base=CCP_BASE, bdos_base=BDOS_BASE, bios_base=bios_base,
                usrcode=usrcode, ccp_bytes=len(ccp_img), bdos_bytes=len(bdos_img),
                bios_bytes=len(bios_img), tpa_top=CCP_BASE, tpa_kb=CCP_BASE // 1024)
    if verbose:
        print("CCP  0x%04X %5d bytes" % (CCP_BASE, len(ccp_img)))
        print("BDOS 0x%04X %5d bytes  (usrcode @ 0x%04X)" % (BDOS_BASE, len(bdos_img), usrcode))
        print("BIOS 0x%04X %5d bytes" % (bios_base, len(bios_img)))
        print("TPA  0x0000-0x%04X (%dK)" % (CCP_BASE - 1, CCP_BASE // 1024))
        print("wrote", out, "(%d bytes)" % len(image))
    return out, info


if __name__ == "__main__":
    build()