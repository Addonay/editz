"""The lists that open over everything."""
import json
import re
import subprocess
import unittest

from window import Harness


class Lists(Harness):
    def rows(self):
        """What the lists say, row by row. Letters that were typed are apart."""
        rows = {}
        for m in re.finditer(rb"([^\n]*)\x01(-?\d+),(-?\d+)\n", self.screen()):
            rows.setdefault(int(m[3]), []).append((int(m[2]), m[1].decode()))
        return ["".join(t for _, t in sorted(rows[y])) for y in sorted(rows)]

    def first(self):
        """The first command in the list."""
        found = next((m[0] for s in self.rows() if (m := re.match(r"[a-z ]+: [a-z ]+", s))), "")
        return found.strip()

    def test_commands_are_remembered(self):
        self.start("text\n")
        for _ in range(2):
            self.key(b"\x10", 0.3)
            self.key(b"select all", 0.3)
            wanted = self.first()
            self.key(b"\r", 0.3)
        self.key(b"\x10", 0.3)
        self.key(b"minimap", 0.3)
        self.key(b"\r", 0.3)
        self.assertIn("select", wanted)
        # The one that was run most often is first.
        self.key(b"\x10", 0.3)
        self.assertEqual(self.first(), wanted)
        kept = json.loads(next(self.home.glob("state/*/commands.json")).read_text())
        self.assertEqual([(x["typed"], x["times"]) for x in kept], [("minimap", 1), ("select all", 2)])
        # Up brings back what was typed, and Down goes the other way.
        self.key(b"\x1b[A", 0.3)
        self.assertIn("minimap", self.first())
        self.key(b"\x1b[A", 0.3)
        self.assertEqual(self.first(), wanted)
        self.key(b"\x1b[B", 0.3)
        self.assertIn("minimap", self.first())
        self.key(b"\x1b[B", 0.3)
        self.assertIn("Execute a command…", self.rows())
        self.key(b"\x1b", 0.3)
        # The next start still knows.
        self.x("keyup", "Alt_L")
        self.key(b"\x11", 0.3)
        self.app.wait(timeout=4)
        self.again()
        self.key(b"\x10", 0.4)
        self.assertEqual(self.first(), wanted)

    def again(self):
        self.app = subprocess.Popen([self.exe, "--foreground", self.path.name], cwd=self.home, env=self.app_env, stderr=self.errors)
        self.win = self.x("search", "--sync", "--onlyvisible", "--pid", self.app.pid).splitlines()[-1]
        self.x("windowfocus", "--sync", self.win)
        self.read(1)

    def prepare(self, settings):
        for name in ("one", "two"):
            (self.home/name).mkdir()
        state = self.home/"state/editz-gui"
        state.mkdir(parents=True)
        (state/"projects.json").write_text(json.dumps([{"path": str(self.home)}, {"path": str(self.home/"one")}]))

    def test_projects_leave_out_the_open_one(self):
        self.start("text\n")
        self.key(b"\x12", 0.5)  # Ctrl+R
        rows = self.rows()
        self.assertIn("Recent Projects", rows)
        self.assertTrue(any(s.startswith("one") for s in rows), rows)
        self.assertNotIn("This Window", rows)
        self.assertFalse(any(s.startswith("home") for s in rows), rows)


if __name__ == "__main__":
    unittest.main()
