# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""console — 80x25 terminal model for CPM_Workstation.

CONOUT byte stream updates an 80x25 screen buffer with cursor,
scrolling, tab stops (8), backspace, form-feed clear, BEL counter.
Tier-2 console escapes (M7): a minimal VT100-style subset —
ESC [ r;c H position, ESC [ K erase-to-EOL, ESC [ J erase-to-EOS,
ESC [ 2 J clear+home, ESC [ n A/B/C/D cursor moves. Unknown
sequences are consumed and ignored.
"""
WIDTH = 80
HEIGHT = 25


class Console:
    def __init__(self):
        self.screen = [[" "] * WIDTH for _ in range(HEIGHT)]
        self.row = 0
        self.col = 0
        self.bel_count = 0
        self.in_queue = []
        self.capture = []          # raw CONOUT stream for tests
        self.capture_on = False
        self._esc = 0              # 0 none, 1 got ESC, 2 in CSI
        self._esc_params = ""

    # ------------------------------------------------------------ input
    def type_keys(self, data):
        if isinstance(data, str):
            data = data.encode("latin-1")
        self.in_queue.extend(data)

    def key_pending(self):
        return 1 if self.in_queue else 0

    def key_read(self):
        if not self.in_queue:
            return 0x1A
        return self.in_queue.pop(0)

    # ----------------------------------------------------------- output
    def conout(self, ch):
        ch &= 0xFF
        if self.capture_on:
            self.capture.append(ch)
        if self._esc:
            self._conout_esc(ch)
            return
        if ch == 0x1B:                     # ESC: start of a sequence
            self._esc = 1
        elif ch == 0x08:                     # backspace
            self.col = max(0, self.col - 1)
        elif ch == 0x09:                   # tab
            n = 8 - (self.col % 8)
            for _ in range(n):
                self._put(" ")
        elif ch == 0x0A:                   # line feed
            self.row += 1
            if self.row >= HEIGHT:
                self.scroll()
                self.row = HEIGHT - 1
        elif ch == 0x0D:                   # carriage return
            self.col = 0
        elif ch == 0x0C:                   # form feed: clear
            self.screen = [[" "] * WIDTH for _ in range(HEIGHT)]
            self.row = self.col = 0
        elif ch == 0x07:                   # bell
            self.bel_count += 1
        elif 0x20 <= ch <= 0x7E:
            self._put(chr(ch))
        # other control chars are ignored

    def _conout_esc(self, ch):
        """Tier-2: state machine for ESC sequences."""
        if self._esc == 1:
            if ch == 0x5B:                 # [
                self._esc = 2
                self._esc_params = ""
            else:                           # lone ESC: cancel
                self._esc = 0
            return
        # in CSI: collect parameter bytes 0x30-0x3F + intermediates
        if 0x30 <= ch <= 0x3F:
            self._esc_params += chr(ch)
            return
        self._esc = 0
        if ch == 0x48:                      # H: position (1-based)
            parts = self._esc_params.replace(";", " ").split()
            try:
                r = int(parts[0]) if parts else 1
                c = int(parts[1]) if len(parts) > 1 else 1
            except ValueError:
                return
            self.row = max(0, min(HEIGHT - 1, r - 1))
            self.col = max(0, min(WIDTH - 1, c - 1))
        elif ch == 0x4B:                    # K: erase to end of line
            for i in range(self.col, WIDTH):
                self.screen[self.row][i] = " "
        elif ch == 0x4A:                    # J: erase to end of screen
            if self._esc_params == "2":
                self.screen = [[" "] * WIDTH for _ in range(HEIGHT)]
                self.row = self.col = 0
            else:
                for i in range(self.col, WIDTH):
                    self.screen[self.row][i] = " "
                for r in range(self.row + 1, HEIGHT):
                    self.screen[r] = [" "] * WIDTH
        elif ch in (0x41, 0x42, 0x43, 0x44):    # A/B/C/D cursor moves
            try:
                n = int(self._esc_params) if self._esc_params else 1
            except ValueError:
                n = 1
            n = max(1, n)
            if ch == 0x41:
                self.row = max(0, self.row - n)
            elif ch == 0x42:
                self.row = min(HEIGHT - 1, self.row + n)
            elif ch == 0x43:
                self.col = min(WIDTH - 1, self.col + n)
            else:
                self.col = max(0, self.col - n)
        # other finals are consumed and ignored

    def _put(self, s):
        for ch in s:
            self.screen[self.row][self.col] = ch
            self.col += 1
            if self.col >= WIDTH:
                self.col = 0
                self.row += 1
                if self.row >= HEIGHT:
                    self.scroll()
                    self.row = HEIGHT - 1

    def scroll(self):
        self.screen.pop(0)
        self.screen.append([" "] * WIDTH)

    # ------------------------------------------------------------- view
    def text(self):
        return "\n".join("".join(r).rstrip() for r in self.screen)

    def last_line(self):
        return "".join(self.screen[self.row]).rstrip()