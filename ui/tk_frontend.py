#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""tk_frontend.py — tkinter front-end for the CPM_Workstation machine.

80x25 screen rendered from the console model, keyboard wired to the
machine's key queue, disk images loadable/savable, run/pause/reset.

Run:  python3 ui/tk_frontend.py            (auto-formats blank disks in
      ./disks/ if missing; build system image first: python3 tools/build.py)
"""
import os
import sys
import tkinter as tk
from tkinter import filedialog, messagebox

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "tools"))

from cpmw import disks                      # noqa: E402
from cpmw.machine import make_machine      # noqa: E402

SYS_IMAGE = os.path.join(ROOT, "assets", "cpm_sys.bin")
BIOS_BASE = 0xF600
WIDTH, HEIGHT = 80, 25
SLICE = 4000                # instructions per timer tick
TICK_MS = 15


class FrontEnd:
    def __init__(self, root):
        self.root = root
        root.title("CPM_Workstation — CP/M 2.2 on an 8080")
        self.drives = {}
        self.paths = {}
        for letter, geo in (("A", disks.FLOPPY), ("B", disks.FLOPPY),
                            ("C", disks.HARDDISK)):
            path = os.path.join(ROOT, "disks", letter.lower() + ".img")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if not os.path.exists(path):
                disks.format_image(path, geo)
            self.paths[letter] = path
            self.drives[{"A": 0, "B": 1, "C": 2}[letter]] = \
                disks.load_drive(path, geo)
        self.machine = None
        self.running = False

        # ---- screen: monospace Text widget, green-on-black
        self.text = tk.Text(root, font=("Courier New", 14), bg="#001100",
                            fg="#33ff66", width=WIDTH, height=HEIGHT,
                            insertbackground="#33ff66", state=tk.DISABLED,
                            wrap=tk.NONE, cursor="arrow")
        self.text.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)

        # ---- control panel
        panel = tk.Frame(root)
        panel.pack(side=tk.RIGHT, fill=tk.Y, padx=6)
        self.b_run = tk.Button(panel, text="Run", width=12,
                               command=self.toggle_run)
        self.b_run.pack(pady=2)
        tk.Button(panel, text="Reset (cold boot)", width=12,
                  command=self.reset).pack(pady=2)
        tk.Button(panel, text="Type CR", width=12,
                  command=lambda: self.type_key("\r")).pack(pady=2)
        tk.Button(panel, text="Type ^C", width=12,
                  command=lambda: self.type_key("\x03")).pack(pady=2)
        tk.Separator(panel).pack(fill=tk.X, pady=6) if hasattr(tk, "Separator") \
            else None
        for letter in ("A", "B", "C"):
            tk.Button(panel, text="Import %s:" % letter, width=12,
                      command=lambda L=letter: self.import_disk(L)).pack(pady=2)
            tk.Button(panel, text="Export %s:" % letter, width=12,
                      command=lambda L=letter: self.export_disk(L)).pack(pady=2)
        self.status = tk.Label(panel, text="stopped", wraplength=110,
                               justify=tk.LEFT)
        self.status.pack(pady=8)

        self.text.bind("<Key>", self.on_key)
        self.reset()

    # ------------------------------------------------------------ machine
    def reset(self):
        with open(SYS_IMAGE, "rb") as f:
            sysimg = f.read()
        self.machine = make_machine(sysimg, disk_a=self.drives[0],
                                    disk_b=self.drives[1],
                                    disk_c=self.drives[2],
                                    bios_base=BIOS_BASE)
        self.machine.boot(BIOS_BASE)
        self.running = False
        self.b_run.config(text="Run")
        self.set_status("cold boot done — press Run")
        self.paint()

    def toggle_run(self):
        self.running = not self.running
        self.b_run.config(text="Pause" if self.running else "Run")

    def tick(self):
        if self.running and self.machine is not None:
            m = self.machine
            for _ in range(8):                 # several slices per tick
                m.run(steps=SLICE)
                if m.console.in_queue:
                    break
            if m.stopped:
                self.running = False
                self.b_run.config(text="Run")
                self.set_status("machine halted (STOP port)")
            else:
                self.set_status("running — %d steps" % m.steps)
            self.paint()
            # flush dirty disk images every ~2s
            if m.steps % 200000 < 8 * SLICE:
                self.save_disks()
        self.root.after(TICK_MS, self.tick)

    # ------------------------------------------------------------ screen
    def paint(self):
        t = self.text
        t.config(state=tk.NORMAL)
        t.delete("1.0", tk.END)
        t.insert(tk.END, self.machine.console.text())
        t.config(state=tk.DISABLED)

    def on_key(self, event):
        if event.keysym in ("Up", "Down", "Left", "Right", "F1", "F2",
                            "F3", "F4", "F5", "F6", "F7", "F8", "F9",
                            "F10", "F11", "F12", "Shift_L", "Shift_R",
                            "Control_L", "Control_R", "Alt_L", "Alt_R",
                            "Caps_Lock", "Escape"):
            return "break"
        ch = event.char
        if ch:
            self.type_key(ch)
        return "break"                       # keep tk from echoing

    def type_key(self, ch):
        if self.machine is not None:
            self.machine.type_keys(ch)

    # ------------------------------------------------------------ disks
    def import_disk(self, letter):
        src = filedialog.askopenfilename(
            title="Import %s: image" % letter,
            filetypes=[("disk image", "*.img *.dsk"), ("all", "*")])
        if not src:
            return
        geo = self.paths and disks.FLOPPY if letter in ("A", "B") \
            else disks.HARDDISK
        try:
            d = disks.load_drive(src, geo, create=False)
        except ValueError as e:
            messagebox.showerror("Import %s:" % letter, str(e))
            return
        self.drives[{"A": 0, "B": 1, "C": 2}[letter]] = d
        self.paths[letter] = src
        self.set_status("imported %s: %s" % (letter, src))
        self.reset()

    def export_disk(self, letter):
        dst = filedialog.asksaveasfilename(
            title="Export %s: image" % letter, defaultextension=".img")
        if not dst:
            return
        with open(self.paths[letter], "rb") as f:
            data = f.read()
        with open(dst, "wb") as f:
            f.write(data)
        self.set_status("exported %s: -> %s" % (letter, dst))

    def save_disks(self):
        for d in self.drives.values():
            disks.save_drive(d)

    def set_status(self, s):
        self.status.config(text=s)

    def on_close(self):
        self.save_disks()
        self.root.destroy()


def main():
    if not os.path.exists(SYS_IMAGE):
        print("system image missing — run: python3 tools/build.py")
        return 1
    root = tk.Tk()
    fe = FrontEnd(root)
    root.protocol("WM_DELETE_WINDOW", fe.on_close)
    fe.tick()
    root.mainloop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())