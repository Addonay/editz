"""Run Editz in a window on an X server of its own.

Tests type the bytes a terminal would send, as those of the terminal's Editz do,
so both editions can be held to the same expectations. What the window shows is
read from a trace that only the copy built for the tests writes.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOFTWARE = Path("/usr/share/vulkan/icd.d")

TRACE = '''        @memcpy(t.front, t.back);
        if (t.app) |a| if (a.env.get("EDITZ_TRACE")) |path| {
            var out: Io.Writer.Allocating = .init(t.gpa);
            defer out.deinit();
            const w = &out.writer;
            try w.writeAll("\\x0c\\n");
            for (0..t.rows) |y| {
                for (t.front[y * t.cols ..][0..t.cols], 0..) |plain_cell, x| {
                    const l = &t.list;
                    const in = l.shown and x >= l.x and y >= l.y and x - @as(usize, @intCast(l.x)) + 1 < l.cols and y - @as(usize, @intCast(l.y)) + 1 < l.rows;
                    const c = if (in) l.cells.items[(y - @as(usize, @intCast(l.y))) * l.cols + x - @as(usize, @intCast(l.x))] else plain_cell;
                    if (c.cp != 0) try w.printUnicodeCodepoint(c.cp);
                }
                try w.writeByte('\\n');
            }
            if (t.list.shown) try w.print("slip={d:.0}\\nslide={d:.0}\\n", .{ t.list.slip, t.list.slide });
            for (a.views.items) |v| if (v.grid.open) for (0..@intCast(v.grid.rows)) |y| {
                const n: usize = @intCast(v.grid.cols);
                for (v.grid.cells.items[y * n ..][0..n]) |c| if (c.cp != 0) try w.printUnicodeCodepoint(c.cp);
                try w.writeByte('\\n');
            };
            for (a.views.items) |v| if (v.grid.open) try w.print("across={d:.0} down={d:.0}\\n", .{ v.text.slide, v.text.drop });
            for ([_]@TypeOf(a.g.below.ops){ a.g.below.ops, a.g.above.ops }) |ops| for (ops.items) |op| if (op.what == .text) {
                const x = op.what.text;
                try w.print("{s}\\x01{d:.0},{d:.0}\\n", .{ x.s, x.x, x.y + t.top() });
            };
            const file = try Io.Dir.cwd().createFile(t.io, path, .{ .truncate = false });
            defer file.close(t.io);
            const end = (try file.stat(t.io)).size;
            try file.writePositionalAll(t.io, out.written(), end);
        };
'''

NAMES = {"A": "Up", "B": "Down", "C": "Right", "D": "Left", "H": "Home", "F": "End", "Z": "shift+Tab"}
SIGNS = {"\\": "backslash", " ": "space", ",": "comma", ".": "period", "/": "slash", "-": "minus",
         "=": "equal", "[": "bracketleft", "]": "bracketright", "`": "grave", ";": "semicolon"}


def mods(n):
    return "".join(name + "+" for bit, name in ((4, "ctrl"), (2, "alt"), (1, "shift")) if (n - 1) & bit)


def sym(code):
    c = chr(code)
    return {27: "Escape", 13: "Return", 9: "Tab", 127: "BackSpace"}.get(code) or SIGNS.get(c, c)


def steps(data):
    """What xdotool has to do for bytes that a terminal would send."""
    s = data.decode()
    while s:
        if m := re.match(r"\x1b\[57443;[\d]+(:3)?u", s):
            yield ["keyup" if m[1] else "keydown", "Alt_L"]
        elif m := re.match(r"\x1b\[(\d+);(\d+)u", s):
            yield ["key", mods(int(m[2])) + sym(int(m[1]))]
        elif m := re.match(r"\x1b\[(?:1;(\d+))?([A-Z])", s):
            yield ["key", mods(int(m[1] or 1)) + NAMES[m[2]]]
        elif m := re.match(r"\x1b([^\x1b\[])", s):
            yield ["key", "alt+" + sym(ord(m[1]))]
        elif m := re.match(r"[\x1b\r\t\x7f]", s):
            yield ["key", sym(ord(m[0]))]
        elif m := re.match(r"[\x01-\x1a]", s):
            yield ["key", "ctrl+" + chr(ord(m[0]) + 96)]
        else:
            m = re.match(r"[^\x00-\x1f\x7f]+", s)
            yield ["type", "--delay", "8", m[0]]
        s = s[m.end():]


class Harness(unittest.TestCase):
    """One X server and one build for each class of tests."""

    @classmethod
    def patch(cls, build):
        """Change the copy of the sources before it is built."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        build = Path(cls.tmp.name)
        cls.exe = os.environ.get("EDITZ_TEST_EXE")
        if not cls.exe:
            cls.exe = cls.make(build)
        read, write = os.pipe()
        server = subprocess.Popen(["Xvfb", "-displayfd", str(write), "-screen", "0", "1600x1000x24", "-nolisten", "tcp"],
                                  pass_fds=[write], stderr=subprocess.DEVNULL)
        os.close(write)
        cls.addClassCleanup(lambda: (server.terminate(), server.wait()))
        with os.fdopen(read) as f:
            number = f.readline().strip()
        cls.env = dict(os.environ, DISPLAY=":" + number, ZER0_BACKEND="x11")
        for name in ("WAYLAND_DISPLAY", "XDG_CONFIG_HOME", "XDG_STATE_HOME"):
            cls.env.pop(name, None)
        if found := sorted(SOFTWARE.glob("lvp_icd*.json")):
            cls.env["VK_DRIVER_FILES"] = str(found[0])

    @classmethod
    def make(cls, build):
        shutil.copytree(ROOT/"src", build/"src")
        (build/"assets").symlink_to(ROOT/"assets")
        for name in ("build.zig", "build.zig.zon", "test_runner.zig"):
            shutil.copy(ROOT/name, build)
        (build/"zig-pkg").symlink_to(ROOT/"zig-pkg")
        screen = build/"src/window/screen.zig"
        text = screen.read_text()
        assert text.count("        @memcpy(t.front, t.back);\n") == 1
        screen.write_text(text.replace("        @memcpy(t.front, t.back);\n", TRACE))
        cls.patch(build)
        subprocess.run(["zig", "build", "-Doptimize=debug", "--cache-dir", ROOT/".zig-cache"], cwd=build, check=True)
        return str(build/"zig-out/bin/editz")

    def x(self, *args):
        return subprocess.run(["xdotool", *map(str, args)], env=self.env, check=True, timeout=10,
                              stdout=subprocess.PIPE, text=True).stdout.strip()

    def start(self, text="", name="a.txt", args=(), **settings):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = home = Path(temp.name)/"home"
        home.mkdir()
        self.path = home/name
        if text is not None:
            self.path.write_bytes(text if isinstance(text, bytes) else text.encode())
        config = home/"config/editz-gui"
        config.mkdir(parents=True)
        defaults = dict(git=False, lsp=False, side_open=False, minimap=False, reopen=False, code_size=16)
        (config/"settings.json").write_text(json.dumps(dict(defaults, **settings)))
        self.trace = Path(temp.name)/"trace"  # Not in the project.
        self.app_env = dict(self.env, HOME=str(home), XDG_CONFIG_HOME=str(home/"config"),
                            XDG_STATE_HOME=str(home/"state"), EDITZ_TRACE=str(self.trace))
        for file, content in getattr(self, "files", {}).items():
            (home/file).parent.mkdir(parents=True, exist_ok=True)
            (home/file).write_text(content)
        if settings.get("git"):
            subprocess.run(["git", "init", "-q", home], check=True)
        self.prepare(settings)
        self.errors = open(home/"errors", "w+b")
        self.addCleanup(self.errors.close)
        self.app = subprocess.Popen([self.exe, "--foreground", ".", *([name] if text is not None else []), *args], cwd=home,
                                    env=self.app_env, stderr=self.errors)
        self.addCleanup(self.stop)
        self.seen = 0
        self.output = b""
        self.win = self.x("search", "--sync", "--onlyvisible", "--pid", self.app.pid).splitlines()[-1]
        self.x("windowfocus", "--sync", self.win)
        # It opens maximized.
        self.until(lambda: self.x("getwindowgeometry", self.win).endswith("1600x1000"), "the window is not maximized")
        self.read(0.3)
        self.until(self.screen, "the first picture did not come")
        # Without a window manager, the very first picture is still a small one.
        pictures = lambda: self.trace.read_bytes().split(b"\x0c\n")[1:]
        self.until(lambda: len({len(p.split(b"\n")[0].decode()) for p in pictures()}) > 1, "no picture of the large window came")

    def prepare(self, settings):
        """Put more into the home folder before the editor starts."""

    def stop(self):
        try:
            if self.app.poll() is None:
                self.x("keyup", "Alt_L")
                self.key(b"\x1b")
                self.key(b"\x11")
                if self.app.poll() is None:
                    self.key(b"d")
                self.app.wait(timeout=4)
            self.errors.seek(0)
            errors = self.errors.read()
            self.assertEqual(self.app.returncode, 0, errors[-1500:])
            self.assertNotIn(b"leaked", errors)
        finally:
            if self.app.poll() is None:
                self.app.kill()
                self.app.wait()

    def read(self, seconds):
        """Collect frames for this long, and until no more come."""
        end = time.monotonic() + seconds
        last = end + 1
        while True:
            size = self.trace.stat().st_size if self.trace.exists() else 0
            if size > self.seen:
                with open(self.trace, "rb") as f:
                    f.seek(self.seen)
                    self.output += f.read(size - self.seen)
                self.seen = size
            elif time.monotonic() > end:
                return
            if time.monotonic() > last or self.app.poll() is not None:
                return
            time.sleep(0.04)

    def screen(self):
        """The text of the last frame."""
        return self.output.rpartition(b"\x0c\n")[2]

    def wait_for(self, data):
        end = time.monotonic() + 5
        while data not in self.output and time.monotonic() < end:
            self.read(0.05)
        self.assertIn(data, self.output[-12000:])

    def until(self, check, what):
        end = time.monotonic() + 5
        while time.monotonic() < end:
            if check():
                return
            self.read(0.05)
        self.fail(what)

    def key(self, data, seconds=0.15):
        self.output = b""
        for step in steps(data):
            self.x(*step)
        self.read(seconds)
        return self.output

    def click(self, x, y, button=1, seconds=0.15):
        self.output = b""
        self.x("mousemove", "--window", self.win, x, y)
        time.sleep(0.05)
        self.x("click", button)
        self.read(seconds)
        return self.output

    def click_text(self, text, last=False):
        """Click on a word in a menu or window."""
        found = re.finditer(rb"([^\n]*)\x01(-?\d+),(-?\d+)\n", self.screen())
        for m in reversed(list(found)) if last else found:
            if text in m[1]:
                return self.click(int(m[2]) + 6, int(m[3]) - 5)
        self.fail(f"{text!r} is not in a menu")
