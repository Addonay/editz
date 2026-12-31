"""Change a name in the real editor, then Tab through its other places."""
import unittest

from zeta_editor import Harness

NONE = dict(edit_prediction_provider="none")
CODE = "const old = 1;\nuse(old);\n" + "//\n" * 60 + "again(old, older);\n"


class Renames(Harness):
    def saved(self):
        self.key(b"\x13")
        return self.path.read_text()

    def rename(self, new=b"new"):
        """From the start of the file, put `new` in place of the name on the first line."""
        self.key(b"\x1b[C" * 9)
        self.key(b"\x7f" * 3)
        self.key(new, 0.5)

    def test_tab_goes_there_then_changes(self):
        self.start(CODE, "a.zig", **NONE)
        self.rename()
        self.assertIn(b"rename", self.output)
        # Showing it changes nothing yet.
        self.assertEqual(self.saved(), CODE.replace("old", "new", 1))
        self.key(b"\t")  # changes line 2 and goes on to line 63
        self.assertIn(b"skip", self.output)
        self.assertEqual(self.saved(), CODE.replace("old", "new", 2))
        self.key(b"\t")
        self.assertEqual(self.saved(), CODE.replace("old", "new", 2).replace("again(old", "again(new"))
        self.key(b"\x1a")
        self.assertEqual(self.saved(), CODE.replace("old", "new", 2))
        # Tab is an ordinary key again.
        self.key(b"\t")
        self.assertIn("again(  old, ", self.saved())  # up to the next stop

    def test_skip_and_escape(self):
        self.start(CODE, "a.zig", **NONE)
        self.rename()
        self.key(b"\x1b[Z")
        self.key(b"\t")
        want = CODE.replace("old", "new", 1).replace("again(old", "again(new")
        self.assertEqual(self.saved(), want)
        self.key(b"\x1b")

    def test_escape_gives_tab_back(self):
        self.start(CODE, "a.zig", **NONE)
        self.rename()
        self.key(b"\x1b")
        self.key(b"\t")
        self.assertTrue(self.saved().startswith("const new "))
        self.assertIn("use(old)", self.path.read_text())

    def test_all_places_show_at_once(self):
        self.start("const old = 1;\nuse(old);\nuse(old, old);\n", "a.zig", **NONE)
        self.rename(b'@"x-y"')
        self.assertGreaterEqual(self.output.count(b'@"x-y"'), 3)
        self.assertIn(b"left", self.output)
        for _ in range(6):  # More than there are places.
            self.key(b"\t")
        self.assertEqual(self.saved(), 'const @"x-y" = 1;\nuse(@"x-y");\nuse(@"x-y", @"x-y");\n')

    def test_out_of_sight(self):
        self.start("const old = 1;\n" + "//\n" * 60 + "again(old);\n", "a.zig", **NONE)
        self.rename()
        self.assertIn(b"line", self.output)
        self.key(b"\t")
        self.assertIn("again(old)", self.saved())
        self.key(b"\t")
        self.assertIn("again(new)", self.saved())

    def test_setting(self):
        self.start(CODE, "a.zig", rename_jumps=False, **NONE)
        self.rename()
        self.assertNotIn(b"rename", self.output)

    def test_server_knows_the_scope(self):
        self.start(CODE, "a.zig", lsp=True, **NONE)
        self.key(b"\x1b[C" * 7, 0.6)  # Let the server answer.
        self.key(b"\x1b[C" * 2)
        self.key(b"\x7f" * 3)
        self.key(b"new", 0.6)
        self.key(b"\t")
        self.key(b"\x1b")
        self.assertEqual(self.saved(), CODE.replace("old", "new", 2))
        self.assertIn("again(old", self.path.read_text())

    def test_before_zeta(self):
        self.start(CODE, "a.zig")
        self.rename()
        self.key(b"\t", 0.3)
        self.assertEqual(self.saved(), CODE.replace("old", "new", 2))


if __name__ == "__main__":
    unittest.main()
