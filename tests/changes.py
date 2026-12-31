"""What was there before a change, shown in place."""
import subprocess
import unittest

from window import Harness

OLD = "one\ntwo\nthree = old(a)\nfour\ngone 1\ngone 2\nfive\nsix\n"
NEW = "one\ntwo\nthree = brand_new(a)\nfour\nfive\nadded\nsix\n"


class Changes(Harness):
    def prepare(self, settings):
        git = ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-C", self.home]
        self.path.write_text(OLD)
        subprocess.run([*git, "add", self.path.name], check=True)
        subprocess.run([*git, "commit", "-qm", "x"], check=True)
        self.path.write_text(NEW)

    def lines(self):
        """The rows of the text, as seen."""
        rows = self.screen().decode().split("\n")
        words = ("one", "two", "three", "four", "gone", "five", "added", "six")
        out = []
        for r in rows:
            r = r.strip()
            n, _, s = r.partition(" ")
            s = s.strip() if n.isdigit() else r
            if s.startswith(words):
                out.append((int(n) if n.isdigit() else None, s.split("   ")[0].strip("↵ ")))
        return out

    def test_by_key(self):
        self.start("x", git=True)
        self.read(1.5)
        self.assertEqual([s for _, s in self.lines()], NEW.split("\n")[:-1])
        self.key(b"\x1b[B\x1b[B", 0.2)  # line 3
        self.x("key", "ctrl+apostrophe")
        self.read(0.4)
        self.assertEqual(self.lines()[2:5], [(None, "three = old(a)"), (3, "three = brand_new(a)"), (4, "four")])
        # The cursor passes over the row that is not text, both ways.
        self.key(b"\x1b[A", 0.2)
        self.key(b"\x1b[B", 0.2)
        self.key(b"!", 0.5)
        self.assertIn(b"3   !three = brand_new(a)", self.screen())
        self.assertIn((None, "three = old(a)"), self.lines())
        self.key(b"\x1a", 0.3)
        # Lines put in above keep it where it belongs.
        self.key(b"\x1b[A\x1b[A", 0.2)
        self.key(b"\r", 0.5)
        self.assertIn((4, "three = brand_new(a)"), self.lines())
        i = self.lines().index((None, "three = old(a)"))
        self.assertEqual(self.lines()[i + 1][0], 4)
        self.key(b"\x1a", 0.3)
        # All of them, and none.
        self.x("key", "ctrl+shift+apostrophe")
        self.read(0.4)
        rows = self.lines()
        self.assertEqual([s for n, s in rows if n is None], ["three = old(a)", "gone 1", "gone 2"])
        self.assertEqual(rows[rows.index((None, "gone 2")) + 1], (5, "five"))
        self.x("key", "ctrl+shift+apostrophe")
        self.read(0.4)
        self.assertEqual([s for _, s in self.lines()], NEW.split("\n")[:-1])

    def test_by_mouse(self):
        self.start("x", git=True)
        self.read(1.5)
        found = None
        for y in range(40, 300, 6):
            self.click(4, y, seconds=0.1)
            if any(n is None for n, _ in self.lines()):
                found = y
                break
        self.assertIsNotNone(found)
        self.assertEqual(self.lines()[2], (None, "three = old(a)"))
        # Again, on the bar that now is beside both rows.
        self.click(4, found + 4, seconds=0.4)
        self.assertEqual([s for _, s in self.lines()], NEW.split("\n")[:-1])


if __name__ == "__main__":
    unittest.main()
