"""console — 80x25 terminal model for CPM_Workstation.

CONOUT byte stream updates an 80x25 screen buffer with cursor,
scrolling, tab stops (8), backspace, form-feed clear, BEL counter.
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
        if ch == 0x08:                     # backspace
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
        # control chars not modelled (e.g. ESC sequences) are ignored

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