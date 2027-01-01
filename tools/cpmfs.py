#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""cpmfs.py — host-side CP/M 2.2 filesystem for CPM_Workstation disk images.

Reads/writes the same layout the BDOS sees through our BIOS/DPBs:

  drive A:/B: (8" SSSD floppy) : 26 spt, 1KB blocks (bsh=3), off=0,
                                drm=63  (64 dir entries), dsm=249
  drive C:   (5MB hard disk)   : 64 spt, 2KB blocks (bsh=4), off=0,
                                drm=1023 (1024 dir entries), dsm=2559

Directory entries are 32 bytes at data offset 0 (blocks 0.. are reserved
by al0=0C0h). Files are stored in up to 16 extents (256KB max per file).

Usage:
  python3 tools/cpmfs.py IMAGE dir
  python3 tools/cpmfs.py IMAGE put CP/MNAME HOSTFILE
  python3 tools/cpmfs.py IMAGE get CP/MNAME HOSTFILE
  python3 tools/cpmfs.py IMAGE rm CP/MNAME
  python3 tools/cpmfs.py IMAGE format floppy|harddisk
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "cpmw"))
from disks import FLOPPY, HARDDISK  # noqa: E402

BLOCK = {0: 1024, 2: 2048}          # drive type -> block size (bsh 3 / 4)
REC = 128
EXTENT = 16 * 1024                  # 128 records per extent


def geo_of(image_size):
    if image_size == FLOPPY["size"]:
        return dict(geo=FLOPPY, blk=1024, drm=63, dsm=249, dir_blocks=2)
    if image_size == HARDDISK["size"]:
        return dict(geo=HARDDISK, blk=2048, drm=1023, dsm=2559, dir_blocks=16)
    raise SystemExit("unrecognised image size %d" % image_size)


class CpmFs:
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            self.image = bytearray(f.read())
        g = geo_of(len(self.image))
        self.spt = g["geo"]["spt"]
        self.blk = g["blk"]
        self.drm = g["drm"]
        self.dsm = g["dsm"]
        self.dir_blocks = g["dir_blocks"]
        self.blkrec = self.blk // REC              # records per block (8 or 16)

    def save(self):
        with open(self.path, "wb") as f:
            f.write(self.image)

    # ------------------------------------------------------------ directory
    def entries(self):
        out = []
        for n in range(self.drm + 1):
            e = bytes(self.image[n * 32:(n + 1) * 32])
            if e[0] == 0xE5:
                continue
            out.append((n, e))
        return out

    def _parse_name(self, name):
        if "." in name:
            base, _, typ = name.partition(".")
        else:
            base, typ = name, ""
        if len(base) > 8 or len(typ) > 3:
            raise SystemExit("bad CP/M name %r" % name)
        return (base.upper().ljust(8) + typ.upper().ljust(3)).encode()

    def _blocks_used(self):
        used = set(range(self.dir_blocks))         # directory blocks
        for _, e in self.entries():
            if self.blk == 1024:
                for i in range(16):
                    if e[16 + i]:
                        used.add(e[16 + i])
            else:
                for i in range(8):
                    b = e[16 + 2 * i] | (e[17 + 2 * i] << 8)
                    if b:
                        used.add(b)
        return used

    # ------------------------------------------------------------------ put
    def put(self, name, data):
        nm = self._parse_name(name)
        if len(data) == 0:
            raise SystemExit("empty file not supported")
        data = data + b"\x1A" * ((-len(data)) % REC)   # pad to record size
        nexts = iter(sorted(set(range(self.dsm + 1)) - self._blocks_used()))
        exts = (len(data) + EXTENT - 1) // EXTENT
        if exts > 16:
            raise SystemExit("file too large (>16 extents)")
        placed = []
        for ex in range(exts):
            chunk = data[ex * EXTENT:(ex + 1) * EXTENT]
            rc = min(128, len(chunk) // REC)
            nblk = (rc * REC + self.blk - 1) // self.blk
            blocks = []
            for _ in range(nblk):
                try:
                    blocks.append(next(nexts))
                except StopIteration:
                    raise SystemExit("disk full")
            # write data blocks
            for i, b in enumerate(blocks):
                off = b * self.blk
                self.image[off:off + self.blk] = \
                    chunk[i * self.blk:(i + 1) * self.blk].ljust(self.blk, b"\x1A")
            placed.append((nm, ex, rc, blocks))
        # write dir entries
        n = 0
        for nm, ex, rc, blocks in placed:
            while n <= self.drm:
                if self.image[n * 32] == 0xE5:
                    break
                n += 1
            if n > self.drm:
                raise SystemExit("directory full")
            e = bytearray(32)
            e[0] = 0                                   # user 0
            e[1:12] = nm
            e[12] = ex                                  # extent
            e[13] = 0                                   # s1
            e[14] = 0                                   # s2 (high extent bits)
            e[15] = rc
            if self.blk == 1024:                       # 1KB blocks: 16 bytes
                for i in range(16):
                    e[16 + i] = blocks[i] if i < len(blocks) else 0
            else:                                      # 2KB blocks: 8 words
                for i in range(8):
                    b = blocks[i] if i < len(blocks) else 0
                    e[16 + 2 * i] = b & 0xFF
                    e[17 + 2 * i] = (b >> 8) & 0xFF
            self.image[n * 32:(n + 1) * 32] = e
            n += 1

    # ------------------------------------------------------------------ get
    def find(self, name):
        nm = self._parse_name(name)
        out = []
        for _, e in self.entries():
            if e[1:12] == nm:
                out.append((e[12] | (e[14] << 8), e))   # (extent#, entry)
        if not out:
            raise SystemExit("no such file %r" % name)
        return [e for _, e in sorted(out)]

    def get(self, name):
        data = b""
        for e in self.find(name):
            rc = e[15]
            if rc == 0:
                rc = 128
            if self.blk == 1024:
                for i in range(16):
                    b = e[16 + i]
                    if b == 0 or len(data) >= rc * REC:
                        continue
                    take = min(self.blk, rc * REC - len(data))
                    data += bytes(self.image[b * self.blk:b * self.blk + take])
            else:
                for i in range(8):
                    b = e[16 + 2 * i] | (e[17 + 2 * i] << 8)
                    if b == 0 or len(data) >= rc * REC:
                        continue
                    take = min(self.blk, rc * REC - len(data))
                    data += bytes(self.image[b * self.blk:b * self.blk + take])
        return data

    def rm(self, name):
        nm = self._parse_name(name)
        hit = 0
        for n, e in self.entries():
            if e[1:12] == nm:
                self.image[n * 32] = 0xE5
                hit += 1
        if not hit:
            raise SystemExit("no such file %r" % name)

    def dir(self):
        seen = {}
        for _, e in self.entries():
            if e[0] > 31:                  # user number
                continue
            nm = e[1:12].decode("ascii", "replace").rstrip()
            rc = e[15] or 128
            key = nm
            seen[key] = max(seen.get(key, 0), rc * REC)
        for nm in sorted(seen):
            print("%-12s %6d bytes" % (nm, seen[nm]))
        if not seen:
            print("(empty)")


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 1
    image, cmd = argv[1], argv[2]
    if cmd == "format":
        g = {"floppy": FLOPPY, "harddisk": HARDDISK}[argv[3]]
        from disks import format_image
        format_image(image, g)
        print("formatted %s (%d bytes)" % (image, g["size"]))
        return 0
    fs = CpmFs(image)
    if cmd == "dir":
        fs.dir()
    elif cmd == "put":
        with open(argv[4], "rb") as f:
            fs.put(argv[3], f.read())
        fs.save()
    elif cmd == "get":
        with open(argv[4], "wb") as f:
            f.write(fs.get(argv[3]))
    elif cmd == "rm":
        fs.rm(argv[3])
        fs.save()
    else:
        print(__doc__)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))