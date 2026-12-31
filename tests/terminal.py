"""The terminal in the panel at the bottom."""
import os
import time
import unittest

from window import Harness


class Terminal(Harness):
    def prepare(self, settings):
        self.app_env.update(SHELL="/bin/sh", PS1="$ ", ENV="")

    def shows(self, text, seconds=6):
        end = time.monotonic() + seconds
        while text not in self.screen():
            self.assertLess(time.monotonic(), end, f"{text!r} is not in {self.screen().decode()[-900:]}")
            self.read(0.05)

    def there(self, name):
        end = time.monotonic() + 5
        while not (self.home/name).exists() or not (self.home/name).read_text():
            self.assertLess(time.monotonic(), end, f"{name} was not written")
            time.sleep(0.05)
        return (self.home/name).read_text().strip()

    def saved(self, data):
        self.key(b"\x13", 0.3)
        self.assertEqual(self.path.read_bytes(), data)

    def test_terminal(self):
        self.start("text in the file\n")
        self.key(b"\x0a", 0.6)  # Ctrl+J
        self.key(b"tty > out; stty size >> out; pwd >> out\r", 0.4)
        tty, size, cwd = self.there("out").splitlines()
        self.assertTrue(tty.startswith("/dev/pts/"))
        self.assertGreater(int(size.split()[0]), 5)
        self.assertGreater(int(size.split()[1]), 60)
        self.assertEqual(cwd, os.path.realpath(self.home))
        # Ctrl+C is for the program, and nothing goes to the file.
        self.key(b"sleep 60\r", 0.3)
        self.key(b"\x03", 0.3)
        self.key(b"echo $? > code\r", 0.3)
        self.assertEqual(self.there("code"), "130")
        # Hidden and shown again, it is the same shell.
        self.key(b"kept=yes\r", 0.2)
        self.key(b"\x0a", 0.3)
        self.key(b"new ", 0.2)
        self.saved(b"new text in the file\n")
        self.key(b"\x0a", 0.3)
        self.key(b"echo $kept > again\r", 0.3)
        self.assertEqual(self.there("again"), "yes")
        # The panel goes with the shell, and the next one is new.
        self.key(b"exit\r", 0.6)
        self.key(b"more ", 0.2)
        self.saved(b"new more text in the file\n")
        self.key(b"\x0a", 0.6)
        self.key(b"echo [$kept] > fresh\r", 0.3)
        self.assertEqual(self.there("fresh"), "[]")

    def test_tabs(self):
        self.start("text\n")
        self.key(b"\x0a", 0.6)
        self.key(b"me=one\r", 0.2)
        self.x("key", "ctrl+shift+t")
        self.read(0.6)
        self.key(b"echo [$me] > second\r", 0.3)
        self.assertEqual(self.there("second"), "[]")
        self.x("key", "ctrl+Prior")
        self.read(0.3)
        self.key(b"echo $me > first; stty size > small\r", 0.3)
        self.assertEqual(self.there("first"), "one")
        self.x("key", "shift+Escape")
        self.read(0.4)
        self.key(b"stty size > large\r", 0.3)
        self.assertGreater(int(self.there("large").split()[0]), 2 * int(self.there("small").split()[0]))
        # Closing one goes to the other, closing that to the code.
        self.x("key", "ctrl+shift+w")
        self.read(0.4)
        self.key(b"echo [$me] > left\r", 0.3)
        self.assertEqual(self.there("left"), "[]")
        self.key(b"exit\r", 0.6)
        self.key(b"new ", 0.2)
        self.saved(b"new text\n")

    def run_in(self, line, name):
        self.key(f"{line} > {name}\r".encode(), 0.3)
        return self.there(name)

    def test_splits_and_docks(self):
        self.start("text\n")
        self.key(b"\x0a", 0.6)
        wide = int(self.run_in("me=one; stty size", "a").split()[1])
        self.x("key", "ctrl+shift+5")
        self.read(0.6)
        self.assertLess(int(self.run_in("stty size", "b").split()[1]), wide * 0.6)
        self.assertEqual(self.run_in("echo [$me]", "c"), "[]")
        self.x("key", "ctrl+alt+Left")
        self.read(0.3)
        self.assertEqual(self.run_in("echo [$me]", "d"), "[one]")
        # The room of a group that ends goes to the other.
        self.key(b"exit\r", 0.6)
        self.assertEqual(int(self.run_in("stty size", "e").split()[1]), wide)
        low = int(self.run_in("stty size", "f").split()[0])
        for side in "right", "left":
            self.x("key", "ctrl+shift+p")
            self.read(0.4)
            self.key(f"terminal on the {side}".encode(), 0.4)
            self.key(b"\r", 0.6)
            rows, cols = map(int, self.run_in("stty size", side).split())
            self.assertGreater(rows, 2 * low)
            self.assertLess(cols, wide * 0.6)
        self.key(b"\x0a", 0.3)
        self.key(b"new ", 0.2)
        self.saved(b"new text\n")

    def test_file_fills_the_window(self):
        self.start("text\n")
        self.key(b"\x0a", 0.6)
        self.x("mousemove", "--window", self.win, 300, 200, "click", 1)
        self.read(0.3)
        self.x("key", "shift+Escape")
        self.read(0.3)
        self.x("key", "ctrl+Home")
        self.key(b"new ", 0.2)
        self.saved(b"new text\n")
        # The terminal comes back over it, and takes the keys.
        self.key(b"\x0a", 0.4)
        self.assertEqual(self.run_in("echo here", "a"), "here")


class Environment(Terminal):
    def prepare(self, settings):
        super().prepare(settings)
        (self.home/".venv/bin").mkdir(parents=True)
        (self.home/".venv/bin/activate").write_text("VENV=on\n")

    test_terminal = test_tabs = test_splits_and_docks = test_file_fills_the_window = None

    def test_environment(self):
        self.start("text\n", terminal_env={"MINE": "a b"})
        self.key(b"\x0a", 0.9)
        self.assertEqual(self.run_in('echo "$MINE $VENV"', "a"), "a b on")


if __name__ == "__main__":
    unittest.main()
