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


if __name__ == "__main__":
    unittest.main()
