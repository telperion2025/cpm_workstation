# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""disks — virtual disk subsystem for CPM_Workstation.

Geometry (docs/02-spec.md):
  drives 0,1 (A:,B:) — 8" SSSD: 77 tracks x 26 sectors x 128 B = 256256 B
  drive 2 (C:)       — 5 MB hard disk: 640 tracks x 64 sectors x 128 B
Port protocol: SEL(D0) TRKL(D1) TRKH(D2) SEC(D3) CMD(D4: 1=read,2=write)
               STATUS(D5: 0 ok / FF error)  DATA(D6: streaming byte).
Sectors are 1-based from the BIOS; stored 0-based in the image.
"""
import os

FLOPPY = dict(spt=26, tracks=77, size=77 * 26 * 128)
HARDDISK = dict(spt=64, tracks=640, size=640 * 64 * 128)


class DiskDrive:
    def __init__(self, image, spt, tracks, readonly=False):
        self.spt = spt
        self.tracks = tracks
        self.size = spt * tracks * 128
        self.readonly = readonly
        if image is None:
            image = bytearray(self.size)
        elif len(image) != self.size:
            raise ValueError("disk image size %d != expected %d" % (len(image), self.size))
        self.image = bytearray(image)
        self.sel_track = 0
        self.sel_sector = 0
        self.op = 0
        self.idx = 0
        self.dirty = False
        self.status = 0

    # ------------------------------------------------------------- ports
    def port_write(self, port, val):
        if port == 0xD1:
            self.sel_track = (self.sel_track & 0xFF00) | val
        elif port == 0xD2:
            self.sel_track = (self.sel_track & 0x00FF) | (val << 8)
        elif port == 0xD3:
            self.sel_sector = val
        elif port == 0xD4:
            self._command(val)

    def port_read(self, port):
        if port == 0xD5:
            return self.status
        if port == 0xD6:
            return self._data_byte()
        return 0

    def _offset(self):
        if self.sel_track >= self.tracks or not (1 <= self.sel_sector <= self.spt):
            return None
        return ((self.sel_track * self.spt) + (self.sel_sector - 1)) * 128

    def _command(self, val):
        self.op = val
        off = self._offset()
        if val == 1:                       # read
            if off is None:
                self.status = 0xFF
                self.idx = None
            else:
                self.status = 0
                self.idx = off
        elif val == 2:                     # write
            if off is None or self.readonly:
                self.status = 0xFF
                self.idx = None
            else:
                self.status = 0
                self.idx = off
        else:
            self.status = 0x81
            self.idx = None

    def _data_byte(self):
        if self.idx is None:
            return 0
        b = self.image[self.idx]
        if self.op == 2:
            pass
        self.idx += 1
        return b

    def data_write_byte(self, val):
        if self.idx is None:
            return
        self.image[self.idx] = val & 0xFF
        self.dirty = True
        self.idx += 1


def load_drive(path, geo, readonly=False, create=True):
    if not os.path.exists(path):
        if not create:
            return None
        d = DiskDrive(None, geo["spt"], geo["tracks"], readonly)
        d.path = path
        return d
    with open(path, "rb") as f:
        img = f.read()
    d = DiskDrive(img, geo["spt"], geo["tracks"], readonly)
    d.path = path
    return d


def save_drive(drive):
    if getattr(drive, "dirty", False) and getattr(drive, "path", None):
        with open(drive.path, "wb") as f:
            f.write(drive.image)
        drive.dirty = False


def format_image(path, geo):
    """Create a blank CP/M disk image (whole disk E5-filled, as a real
    FORMAT would leave it; BDOS reads E5 as 'directory entry free')."""
    d = DiskDrive(None, geo["spt"], geo["tracks"])
    d.image[0:len(d.image)] = b"\xE5" * len(d.image)
    with open(path, "wb") as f:
        f.write(d.image)
    return d