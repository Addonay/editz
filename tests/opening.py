"""Files that a terminal opens, in a window that is there or in a new one."""
import json
import subprocess
import time
import unittest

from window import Harness


class Opening(Harness):
    def prepare(self, settings):
        for name in ("one", "two"):
            (self.home/name/"deep").mkdir(parents=True)
            (self.home/name/f"in_{name}.txt").write_text(f"text of {name}\nsecond line\n")
            (self.home/name/"deep/x.txt").write_text(f"deep in {name}\n")
        (self.home/"one/.git").mkdir()

    def editz(self, *args, cwd=None):
        """Without a window that takes it, this would be a window itself."""
        p = subprocess.Popen([self.exe, *args], cwd=cwd or self.home, env=self.app_env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        def end():
            p.stdout.close()
            if p.poll() is None:
                p.kill()
            p.wait()
        self.addCleanup(end)
        return p

    def handed(self, *args, **more):
        self.output = b""
        self.assertEqual(self.editz(*args, **more).wait(timeout=5), 0)
        self.read(0.5)
        return self.screen()

    def alone(self, *args, cwd=None):
        """Start the first window for a file."""
        self.x("keyup", "Alt_L")
        self.key(b"\x11", 0.3)
        self.app.wait(timeout=4)
        self.app = subprocess.Popen([self.exe, "--foreground", *args], cwd=cwd or self.home, env=self.app_env, stderr=self.errors)
        self.win = self.x("search", "--sync", "--onlyvisible", "--pid", self.app.pid).splitlines()[-1]
        self.x("windowfocus", "--sync", self.win)
        self.output = b""
        self.read(1)
        return self.screen()

    def test_a_window_takes_files_and_folders(self):
        self.start("start\n", side_open=True)
        self.assertIn(b"two", self.screen())  # the sidebar
        for args in (["two/in_two.txt:2"], ["-e", "two/in_two.txt"]):
            seen = self.handed(*args)
            self.assertIn(b"second line", seen)
            # The project is still the same one.
            self.assertIn(b"config", seen)
        # A folder goes there when asked to.
        seen = self.handed("-e", "one")
        self.assertIn(b"in_one.txt", seen)
        self.assertNotIn(b"config", seen)
        # It is open now, so there is no need for another window.
        self.handed("one")
        # With both, the file opens once the folder has.
        seen = self.handed("-e", "two", "two/deep/x.txt")
        self.assertIn(b"deep in two", seen)
        self.assertIn(b"in_two.txt", seen)

    def test_unsaved_files_are_asked_about(self):
        self.start("start\n", side_open=True)
        self.key(b"new ")
        self.assertIn(b"Save changes", self.handed("-e", "one"))
        self.key(b"\x1b", 0.4)
        self.assertIn(b"config", self.screen())
        self.assertIn(b"new start", self.screen())
        # Nothing is left waiting.
        self.assertIn(b"text of two", self.handed("two/in_two.txt"))
        self.key(b"\x1a", 0.2)

    def test_new_windows(self):
        self.start("start\n")
        p = self.editz("-n", "two/in_two.txt")
        self.assertTrue(self.x("search", "--sync", "--onlyvisible", "--pid", p.pid))
        time.sleep(0.5)
        self.assertIsNone(p.poll())
        self.assertNotIn(b"text of two", self.screen())
        # The one with the project gets the file, though the other is newer.
        p2 = self.editz("-w", "one/in_one.txt")
        self.assertTrue(self.x("search", "--sync", "--onlyvisible", "--pid", p2.pid))
        time.sleep(0.5)
        self.assertIsNone(p2.poll())
        # Windows that did not get to tidy up are passed over.
        for q in (p, p2):
            q.kill()
            q.wait()
        self.assertIn(b"text of two", self.handed("two/in_two.txt"))
        self.assertEqual(len(list(self.home.glob("state/*/windows/*.sock"))), 1)

    def test_a_file_alone(self):
        self.start("start\n", side_open=True)
        seen = self.alone("one/deep/x.txt")
        self.assertIn(b"deep in one", seen)
        self.assertNotIn(b"in_one.txt", seen)  # no sidebar
        config = self.home/"config/editz-gui/settings.json"
        self.assertTrue(json.loads(config.read_text())["side_open"])
        # Its folder is the repository, and the setting is not touched.
        self.key(b"\x02", 1)  # Ctrl+B
        self.assertIn(b"in_one.txt", self.screen())
        self.key(b"\x02", 1)
        self.assertNotIn(b"in_one.txt", self.screen())
        self.key(b"\x1b=", 1)  # another setting
        now = json.loads(config.read_text())
        self.assertNotEqual(now["code_size"], 16)
        self.assertTrue(now["side_open"])
        # It is not remembered as a project.
        kept = json.loads(next(self.home.glob("state/*/projects.json")).read_text())
        self.assertNotIn(str(self.home/"one"), [p["path"] for p in kept])
        # Opening a project here brings the sidebar back.
        self.assertIn(b"in_two.txt", self.handed("-e", "two"))


if __name__ == "__main__":
    unittest.main()
