"""The window itself: its buttons, keyboard, mouse, clipboard and closing."""
import json
import subprocess
import unittest

from window import Harness


class Window(Harness):
    def size(self):
        out = self.x("getwindowgeometry", "--shell", self.win)
        got = dict(line.split("=") for line in out.splitlines())
        return int(got["WIDTH"]), int(got["HEIGHT"])

    def title(self):
        return self.x("getwindowname", self.win)

    def saved(self, expected, path=None):
        self.key(b"\x13")
        path = path or self.path
        self.until(lambda: path.exists() and path.read_bytes() == expected,
                   f"expected {expected!r}, got {path.read_bytes() if path.exists() else None!r}")

    def pixel(self, x, y):
        shot = subprocess.run(["import", "-window", self.win, "-crop", f"1x1+{x}+{y}", "-depth", "8", "rgb:-"],
                              env=self.env, check=True, stdout=subprocess.PIPE).stdout
        return tuple(shot[:3])

    def test_typing_undo_and_line_endings(self):
        self.start(b"one\r\ntwo\r\n")
        self.key(b"\x1b[B\x1b[C")
        self.key(b"abc")
        self.saved(b"one\r\ntabcwo\r\n")
        self.key(b"\x1a")
        self.saved(b"one\r\ntwo\r\n")

    def test_clipboard(self):
        self.start("first\nsecond")
        self.key(b"\x1b[1;2F\x03")
        self.key(b"\x1b[1;5F\x16", 0.4)
        self.saved(b"first\nsecondfirst")

    def test_drag_selects(self):
        self.start("some words here\nmore")
        self.x("mousemove", "--window", self.win, 500, 43, "mousedown", 1)
        self.x("mousemove", "--window", self.win, 300, 43)
        self.x("mousemove", "--window", self.win, 5, 43, "mouseup", 1)
        self.read(0.2)
        self.key(b"x")
        self.saved(b"x\nmore")

    def test_themes(self):
        self.start("text")
        w, _ = self.size()
        self.key(b"\x10", 0.4)
        self.assertIn(b"buffer search", self.output)
        self.key(b"\x1b", 0.3)
        self.key(b"\x1b[44;5u", 0.4)
        self.click_text(b"Appearance")
        self.read(0.4)
        # Themes are in a list that opens.
        self.click_text(b"One Dark Pro")
        self.read(0.4)
        self.click_text(b"GitHub Light")
        self.until(lambda: self.settings().get("theme") == "GitHub Light", "the theme did not change")
        self.key(b"\x1b", 0.4)
        self.until(lambda: min(self.pixel(w // 2, 400)) > 230, "the editor is not light")

    def settings(self):
        return json.loads((self.home/"config/editz-gui/settings.json").read_text())

    def test_theme_selector(self):
        self.start("text", theme="One Dark")
        w, _ = self.size()
        dark = lambda: max(self.pixel(w // 2, 700)) < 90
        self.until(dark, "the editor is not dark")
        self.key(b"\x0b", 0.2)
        self.key(b"t", 0.4)
        self.assertIn(b"Select Theme", self.screen())
        # The window shows a theme before it is chosen.
        self.key(b"GitHub Light", 0.4)
        self.until(lambda: not dark(), "no preview")
        self.key(b"\x1b", 0.4)
        self.until(dark, "the preview stayed")
        self.assertEqual(self.settings()["theme"], "One Dark")
        self.key(b"\x0b", 0.2)
        self.key(b"t", 0.3)
        self.key(b"GitHub Light\r", 0.4)
        self.until(lambda: self.settings().get("theme") == "GitHub Light", "the theme did not change")

    def test_language(self):
        self.start("const x = 1;\n", name="thing.odd")
        self.assertIn(b"Unknown", self.screen())
        w, h = self.size()
        # The words at the end of the status bar are apart from each other.
        line = next(l for l in self.screen().split(b"\n") if b"Unknown" in l).decode()
        cell = w / len(line)
        self.click(int((line.index("Unknown") + 3) * cell), h - 12, seconds=0.4)
        self.until(lambda: b"JavaScript" in self.screen(), "the list did not open")
        self.key(b"zig", 0.3)
        self.key(b"\r", 0.4)
        self.assertNotIn(b"Unknown", self.screen())
        self.assertIn(b" Zig ", self.screen())
        self.key(b"\x0b", 0.2)
        self.key(b"m", 0.4)
        self.assertIn(b"(current)", self.screen())
        self.key(b"plain text\r", 0.4)
        self.assertIn(b"Plain Text", self.screen())

    def test_sizes(self):
        self.start("text", ui_size=16, code_size=20)
        both = lambda: (self.settings().get("ui_size"), self.settings().get("code_size"))
        for key, expected in ((b"\x1b[61;5u", (16, 21)), (b"\x1b[45;5u", (16, 20)), (b"\x1b[45;5u", (16, 19)),
                              (b"\x1b[61;6u", (17, 20)), (b"\x1b[45;6u", (16, 19))):
            self.key(key, 0.3)
            self.until(lambda: both() == expected, f"expected {expected}, got {both()}")

    def test_keymap(self):
        self.start("one\ntwo")
        self.key(b"\x0b", 0.2)
        self.key(b"\x13", 0.4)
        self.assertIn(b"Keymap Editor", self.screen())
        self.key(b"duplicate line down", 0.3)
        self.key(b"\x1b[B\r", 0.4)
        self.assertIn(b"Edit Keystroke", self.screen())
        self.key(b"\x1b[57;5u", 0.3)
        self.click_text(b"Save")
        self.until(lambda: "ctrl+9" in json.dumps(self.settings()).lower(), "the key was not saved")
        self.key(b"\x17", 0.4)
        self.key(b"\x1b[57;5u", 0.3)
        self.saved(b"one\none\ntwo")

    def search(self, text):
        self.key(b"\x1b[102;6u", 0.4)
        self.key(text, 0.8)

    def test_search_everywhere(self):
        self.files = {"src/b.txt": "a needle\n", "c.md": "needle needle\n"}
        self.start("no\nneedle here\n")
        self.search(b"needle")
        self.assertIn(b"1/4", self.screen())
        for name in (b"a.txt", b"b.txt", b"c.md"):
            self.assertIn(name, self.screen())
        # To the results, on to the next match, and into its file.
        self.key(b"\x1b[B", 0.2)
        self.key(b"\x1b[B", 0.2)
        self.assertIn(b"2/4", self.screen())
        self.key(b"\r", 0.5)
        self.assertIn("c.md", self.title())
        self.key(b"pin", 0.2)
        self.saved(b"pin needle\n", self.home/"c.md")

    def test_replace_everywhere(self):
        self.files = {"src/b.txt": "a needle\n", "c.md": "needle needle\n"}
        self.start("no\nneedle here\n")
        (self.home/"c.md").chmod(0o640)
        self.search(b"needle")
        self.key(b"\x08", 0.3)
        self.key(b"pin", 0.3)
        self.key(b"\x1b[13;5u", 1)
        b, c = self.home/"src/b.txt", self.home/"c.md"
        self.until(lambda: b.read_text() == "a pin\n" and c.read_text() == "pin pin\n", "not replaced")
        self.assertEqual(c.stat().st_mode & 0o777, 0o640)
        self.key(b"\x1a", 1)
        self.until(lambda: b.read_text() == "a needle\n" and c.read_text() == "needle needle\n", "not taken back")
        self.assertEqual(self.path.read_text(), "no\nneedle here\n")

    def test_tabs_share_a_row_with_the_buttons(self):
        self.files = {"home/b.txt": "other"}
        self.start("text", args=("home/b.txt",), side_open=True, side_right=True)
        w, _ = self.size()
        first = self.screen().split(b"\n")[0]
        self.assertIn(b"a.txt", first)
        self.assertIn(b"home", first)  # the project, over the sidebar
        self.click(150, 1)  # also at the very edge, where a resize begins
        self.assertIsNone(self.app.poll())
        self.click(150, 18, seconds=0.4)
        self.until(lambda: "b.txt" in self.title(), self.title())
        # Between the tabs and the sidebar there is nothing to click.
        self.click(w // 2, 18, seconds=0.4)
        self.assertIn("b.txt", self.title())

    def test_scrolling(self):
        self.start("".join(f"line {i}\n" for i in range(300)))
        self.click(500, 300)
        self.x("click", "--repeat", 10, "--delay", 10, 5)
        self.read(0.8)
        self.assertIn(b"line 30 ", self.screen())
        self.assertNotIn(b"line 28 ", self.screen())
        self.x("click", "--repeat", 40, "--delay", 10, 4)
        self.read(0.8)
        self.assertIn(b"line 0 ", self.screen())

    def test_rounded_corners(self):
        self.start("text", theme="GitHub Light")
        w, h = self.size()
        # Maximized it has none.
        self.until(lambda: min(self.pixel(0, 0)) > 200, "the corner is not filled")
        self.x("mousemove", "--window", self.win, w // 2, 18, "click", "--repeat", 2, "--delay", 60, 1)
        self.until(lambda: self.size() != (w, h), "the window is still maximized")
        self.read(0.3)
        w, h = self.size()
        self.assertEqual((w, h), (1360, 796))
        self.until(lambda: min(self.pixel(w // 2, 5)) > 200, f"the first row is not light: {self.pixel(w // 2, 5)}")
        # The black root window shows through.
        for x, y in ((0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)):
            self.assertEqual(self.pixel(x, y), (0, 0, 0))

    def test_resizing(self):
        self.start("text")
        for w, h in ((680, 440), (300, 200), (1500, 900), (1360, 756)):
            self.x("windowsize", self.win, w, h)
            self.read(0.3)
            self.assertIsNone(self.app.poll())
        self.assertEqual(self.size(), (1360, 756))
        self.key(b"a")
        self.saved(b"atext")

    def test_title_names_the_file(self):
        self.start("text")
        self.until(lambda: "a.txt" in self.title(), self.title())

    def test_close_asks_first(self):
        self.start("text")
        self.key(b"new ")
        w, _ = self.size()
        self.click(w - 22, 18, seconds=0.4)
        self.assertIsNone(self.app.poll())
        self.key(b"\x1b")
        self.assertEqual(self.path.read_text(), "text")
        self.click(w - 22, 18, seconds=0.4)
        self.key(b"s")
        self.app.wait(timeout=4)
        self.assertEqual(self.path.read_text(), "new text")

    def test_tabs_while_scrolled(self):
        self.files = {"b.txt": "other file\n"}
        self.start("line\n" * 200, args=("b.txt",))
        w, h = self.size()

        def tab(name):
            line = self.screen().split(b"\n")[0].decode()
            self.click((line.index(name) + 2) * w / len(line), 18, seconds=0.3)

        tab("a.txt")
        self.until(lambda: b"other file" not in self.screen(), "the first file is not shown")
        # Stop between two rows, for each of these.
        for _ in range(4):
            self.click(w // 2, h // 2, button=5, seconds=0.4)
            tab("b.txt")
            self.until(lambda: b"other file" in self.screen(), "the tab did not take the click")
            tab("a.txt")
            self.until(lambda: b"other file" not in self.screen(), "the tab did not take the click")

    def test_close(self):
        self.start("text")
        w, _ = self.size()
        self.click(w - 22, 18)
        self.app.wait(timeout=4)

    def test_settings_of_the_terminal_stay(self):
        self.start("text")
        self.key(b"\x1b")
        self.stop()
        own = self.home/"config/editz-gui/settings.json"
        own.unlink()
        theirs = self.home/"config/editz/settings.json"
        theirs.parent.mkdir()
        theirs.write_text('{"theme": "Nord"}')
        subprocess.run([self.exe, "--smoke", "a.txt"], cwd=self.home, env=self.app_env, check=True, timeout=20)
        self.assertEqual(json.loads(own.read_text())["theme"], "Nord")
        self.assertEqual(theirs.read_text(), '{"theme": "Nord"}')


if __name__ == "__main__":
    unittest.main()
