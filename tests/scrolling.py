"""What shows while the terminal is resized and the sidebar scrolls."""
import re
import subprocess
import unittest

from window import Harness


class Scrolling(Harness):
    def picture(self, x, y, w, h):
        return subprocess.run(["import", "-window", self.win, "-crop", f"{w}x{h}+{x}+{y}", "-depth", "8", "rgb:-"],
                              env=self.env, check=True, stdout=subprocess.PIPE).stdout

    def prepare(self, settings):
        self.app_env.update(SHELL="/bin/sh", PS1="$ ", ENV="")

    def test_resizing_the_terminal_keeps_the_text(self):
        self.start("".join(f"line {i} MMMMMMMM\n" for i in range(200)), blink=False)
        self.key(b"\x0a", 0.6)  # Ctrl+J
        lines = self.screen().decode().split("\n")
        rows = next(i for i, s in enumerate(lines) if "line 0" in s)
        edge = next(i for i, s in enumerate(lines[:rows]) if s.strip().startswith("sh"))
        y = round(6 + edge * 994 / rows)
        text = lambda: self.picture(60, 60, 440, y - 70)
        head = lambda: self.picture(150, y + 3, 150, 18)
        # No line goes on in what is above the terminal.
        self.assertEqual(len(set(zip(*[iter(head())] * 3))), 1)
        before = text()
        self.x("mousemove", "--window", self.win, 700, y + 2, "mousedown", 1)
        for to in range(y, y - 260, -9):
            self.x("mousemove", "--window", self.win, 700, to)
            self.read(0.02)
        self.assertNotEqual(text(), before, "the terminal did not become larger")
        for to in [*range(y - 260, y, 9), y + 2]:
            self.x("mousemove", "--window", self.win, 700, to)
            self.read(0.02)
        self.x("mouseup", 1)
        self.read(0.4)
        self.assertEqual(text(), before)
        self.assertEqual(len(set(zip(*[iter(head())] * 3))), 1)

    def names(self, n=120):
        self.files = {f"f{i:03}.txt": f"this is {i}\n" for i in range(n)}

    def test_the_sidebar_scrolls_by_pixels(self):
        self.names()
        self.start("text", side_open=True)
        self.click(100, 400, button=5, seconds=0.6)
        slips = {int(x) for x in re.findall(rb"slip=(\d+)", self.output)}
        self.assertGreater(len(slips), 3, slips)
        self.assertIn(b"slip=0\n", self.screen())
        # It stops at both ends.
        self.x("click", "--repeat", 80, "--delay", 5, 5)
        self.read(0.8)
        self.assertIn(b"f119.txt", self.screen())
        self.x("click", "--repeat", 80, "--delay", 5, 4)
        self.read(0.8)
        self.assertIn(b"a.txt", self.screen())
        self.assertIn(b"slip=0\n", self.screen())

    def test_a_click_between_two_rows(self):
        self.names()
        self.start("text", side_open=True)
        shot = self.screen().decode().split("\n")
        rows = next(i for i, s in enumerate(shot) if s.startswith("slip="))
        high = 1000 / rows
        slip = self.between()
        shot = self.screen().decode().split("\n")
        row = 20
        name = re.search(r"f(\d+)\.txt", shot[row])[1]
        self.click(100, round((row + 0.5) * high - slip) + 3, seconds=0.5)
        self.until(lambda: f"this is {int(name)}\n".encode() in re.sub(rb" +\n", b"\n", self.screen()), f"{name} was not opened")

    def test_the_sidebar_moves_sideways(self):
        deep = "/".join(f"level{i}" for i in range(12))
        self.files = {f"{deep}/bottom.txt": "the deepest\n", "z.txt": "z\n"}
        self.start("text", side_open=True)
        self.assertNotIn(b"slide=1", self.screen())
        # With the keyboard, every level comes into view.
        self.key(b"\x1b[101;3u", 0.3)  # Alt+E
        self.key(b"\x1b[H", 0.3)
        self.key(b"l", 0.3)  # To "level0".
        for i in range(12):
            self.until(lambda: f"level{i}".encode() in self.screen(), f"level{i} is not in view")
            self.key(b"\x1b[C", 0.3)
            self.key(b"\x1b[B", 0.3)
        self.until(lambda: b"bottom.txt" in self.screen(), "the deepest file is not in view")
        column = lambda name: next(l.index(name) for l in self.screen().decode().split("\n") if name in l)
        # Each level is as far in as the one before it.
        self.assertEqual({column(f"level{i + 1}") - column(f"level{i}") for i in range(9, 11)}, {3})
        # With a sideways wheel, back to the start and to the end.
        self.output = b""
        self.click(100, 200, button=6, seconds=0.6)
        self.assertGreater(len(set(self.moves(b"slide"))), 1)
        self.x("click", "--repeat", 30, "--delay", 5, 6)
        self.until(lambda: b"level0" in self.screen() and b"z.txt" in self.screen(), "it did not get back")
        self.until(lambda: self.moves(b"slide")[-1] == 0, "it does not stop at the start")
        self.assertNotIn(b"bottom.txt", self.screen())
        self.x("click", "--repeat", 30, "--delay", 5, 7)
        self.until(lambda: b"bottom.txt" in self.screen(), "it did not get to the end")
        # Shift and the wheel do the same.
        self.x("keydown", "Shift_L")
        self.x("click", "--repeat", 30, "--delay", 5, 4)
        self.x("keyup", "Shift_L")
        self.until(lambda: b"level0" in self.screen(), "Shift and the wheel did nothing")
        # So does the bar at the bottom.
        self.read(0.4)
        found = False
        for y in range(974, 940, -3):
            self.x("mousemove", "--window", self.win, 40, y, "mousedown", 1)
            self.x("mousemove", "--window", self.win, 120, y)
            self.x("mousemove", "--window", self.win, 400, y)
            self.read(0.2)
            found = b"bottom.txt" in self.screen()
            self.x("mouseup", 1)
            if found:
                break
        self.assertTrue(found, "the bar did nothing")

    def moves(self, what):
        """How far it was moved in the pictures since the last event."""
        return [int(x) for x in re.findall(what + rb"=(\d+)", self.output)]

    def table(self):
        rows = ["id,name," + ",".join(f"col{c}" for c in range(30))]
        rows += [f"{r},row{r}," + ",".join(f"v{r}x{c}" for c in range(30)) for r in range(300)]
        self.start("\n".join(rows) + "\n", name="a.csv")
        self.assertIn(b"row0 ", self.screen())

    def test_a_table_scrolls(self):
        self.table()
        self.click(500, 400, button=5, seconds=0.6)
        self.assertGreater(len(set(self.moves(b"down"))), 1)
        self.assertNotIn(b"row0 ", self.screen())
        self.assertIn(b"name", self.screen())  # its head stays
        self.x("click", "--repeat", 150, "--delay", 5, 5)
        self.until(lambda: b"row299 " in self.screen(), "it did not get there")
        self.x("click", "--repeat", 150, "--delay", 5, 4)
        self.until(lambda: b"row0 " in self.screen(), "it did not get there")
        self.until(lambda: self.moves(b"down")[-1] == 0, "it does not stop at the start")
        # Sideways, too.
        self.click(500, 400, button=7, seconds=0.6)
        self.assertGreater(len(set(self.moves(b"across"))), 1)
        self.x("click", "--repeat", 60, "--delay", 5, 7)
        self.until(lambda: b"v0x29" in self.screen(), "it did not get there")
        self.x("click", "--repeat", 60, "--delay", 5, 6)
        self.until(lambda: b"row0 " in self.screen(), "it did not get there")
        self.until(lambda: self.moves(b"across")[-1] == 0, "it does not stop at the start")

    def test_text_moves_sideways_by_pixels(self):
        line = "".join(f"<{i:03}>" for i in range(100))
        self.start((line + "\n") * 60, blink=False, wrap="never", minimap=False)
        # The window has just become a large one; wait until that shows.
        self.read(1)
        numbers = self.picture(0, 100, 40, 300)
        self.click(500, 400, button=7, seconds=0.6)
        self.assertGreater(len(set(self.moves(b"across"))), 1)
        self.assertNotIn(b"<000>", self.screen())
        self.assertEqual(self.picture(0, 100, 40, 300), numbers)
        self.x("click", "--repeat", 90, "--delay", 5, 7)
        self.until(lambda: b"<099>" in self.screen(), "it did not get there")
        self.x("click", "--repeat", 90, "--delay", 5, 6)
        self.until(lambda: b"<000>" in self.screen(), "it did not get there")
        self.until(lambda: self.moves(b"across")[-1] == 0, "it does not stop at the start")

    def between(self):
        """Drag the scrollbar of the sidebar to about the middle of a row."""
        for x in range(200, 212, 2):
            self.x("mousemove", "--window", self.win, x, 60, "mousedown", 1)
            for y in range(66, 110):
                self.x("mousemove", "--window", self.win, x, y)
                self.read(0.03)
                found = re.findall(rb"slip=(\d+)", self.screen())
                if found and 8 <= int(found[-1]) <= 16:
                    self.x("mouseup", 1)
                    self.read(0.1)
                    return int(found[-1])
                if y == 72 and (not found or int(found[-1]) == 0):
                    break
            self.x("mouseup", 1)
        self.fail("the scrollbar of the sidebar was not found")


if __name__ == "__main__":
    unittest.main()
