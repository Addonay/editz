"""Letters that are not one cell wide, or not written from left to right."""
import unittest

from window import Harness


class Letters(Harness):
    def click(self, x, y):
        self.x("mousemove", "--window", self.win, int(x), int(y), "click", 1)
        self.read(0.3)

    def saved(self, data):
        self.key(b"\x13", 0.3)
        self.assertEqual(self.path.read_bytes(), data)

    def test_emoji_are_one_character(self):
        self.start("a👨‍👩‍👧🇰🇪b\n")
        self.x("key", "ctrl+Home", "Right", "Right", "Right")
        self.key(b"\x7f", 0.2)
        self.saved("a👨‍👩‍👧b\n".encode())
        self.x("key", "Left", "Delete")
        self.saved("ab\n".encode())

    def test_right_to_left(self):
        self.start("abcd\nسلام\n")
        # Where `abcd` is, the first letter of the word is above the `d`.
        self.click(71, 69)
        self.key(b"1", 0.2)
        self.saved("abcd\nسلام1\n".encode())
        self.click(109, 69)
        self.key(b"2", 0.2)
        self.saved("abcd\n2سلام1\n".encode())


if __name__ == "__main__":
    unittest.main()
