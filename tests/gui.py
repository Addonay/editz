"""Drive the native window on an isolated X11 server. Run after zig build."""
import os
from pathlib import Path
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
EXE = ROOT / "zig-out/bin/editz"


def x(*args):
    return subprocess.check_output(["xdotool", *map(str, args)], timeout=4).decode().strip()


def key(*args):
    x("key", "--delay", 55, *args)
    time.sleep(.16)


def type_text(value):
    x("type", "--delay", 20, value)
    time.sleep(.16)


def until(check, description):
    end = time.monotonic() + 4
    while time.monotonic() < end:
        if check():
            return
        time.sleep(.05)
    raise AssertionError(description)


def saved(path, expected):
    key("ctrl+s")
    until(lambda: path.exists() and path.read_bytes() == expected,
          f"expected {expected!r} in {path.name}, got {path.read_bytes() if path.exists() else None!r}")


def run(folder):
    path = folder / "alpha.txt"
    path.write_bytes(b"one\r\ntwo\r\n")
    other = folder / "beta.txt"
    other.write_bytes(b"beta")
    nested = folder / "src"
    nested.mkdir()
    (nested / "main.zig").write_text("const one = 1;\n")
    with subprocess.Popen([EXE, "alpha.txt:2:2", "beta.txt"], cwd=folder,
                          stderr=subprocess.PIPE, text=True) as app:
        try:
            win = x("search", "--sync", "--onlyvisible", "--name", "editz").splitlines()[-1]
            x("windowfocus", win)
            time.sleep(.75)
            def title(name):
                until(lambda: name in x("getwindowname", win), "expected tab " + name)
            title("alpha.txt")
            type_text("abc")
            saved(path, b"one\r\ntabcwo\r\n")
            key("ctrl+z")
            saved(path, b"one\r\ntwo\r\n")
            key("ctrl+y")
            saved(path, b"one\r\ntabcwo\r\n")
            key("ctrl+f")
            type_text("abc")
            key("Return", "Escape")
            type_text("x")
            saved(path, b"one\r\ntxwo\r\n")
            key("ctrl+h")
            type_text("o")
            key("Tab")
            type_text("00")
            key("ctrl+Return", "Escape")
            saved(path, b"00ne\r\ntxw00\r\n")
            key("ctrl+z")
            saved(path, b"one\r\ntxwo\r\n")
            key("ctrl+Home", "shift+End", "ctrl+c", "ctrl+Tab")
            title("beta.txt")
            key("ctrl+End", "ctrl+v")
            time.sleep(.25)
            saved(other, b"betaone")
            x("mousemove", "--window", win, 58, 12, "click", 1)
            title("alpha.txt")
            key("ctrl+e")
            type_text("mnzig")
            key("Return")
            title("main.zig")
            key("ctrl+n")
            title("untitled")
            type_text("fresh")
            key("ctrl+s")
            type_text("new.txt")
            key("Return")
            title("new.txt")
            assert (folder / "new.txt").read_bytes() == b"fresh"
            key("ctrl+p")
            type_text("toggle sidebar")
            key("Return", "ctrl+b")
            x("windowsize", win, 680, 440)
            time.sleep(.4)
            x("windowsize", win, 1360, 756)
            time.sleep(.4)
            # The tree is on the right. src is expanded, with main.zig under it.
            x("mousemove", "--window", win, 1190, 66, "click", 1)
            title("main.zig")
            type_text("draft")
            key("ctrl+q", "Escape")
            assert app.poll() is None
            key("ctrl+w", "d")
            title("new.txt")
            assert (nested / "main.zig").read_text() == "const one = 1;\n"
            key("ctrl+End")
            type_text("local")
            (folder / "new.txt").write_bytes(b"outside")
            key("ctrl+s")
            assert (folder / "new.txt").read_bytes() == b"outside"
            key("ctrl+shift+s")
            type_text("beta.txt")
            key("Return")
            assert other.read_bytes() == b"betaone"
            key("ctrl+a")
            type_text("recovered.txt")
            key("Return")
            title("recovered.txt")
            assert (folder / "recovered.txt").read_bytes() == b"freshlocal", (folder / "recovered.txt").read_bytes()
            # Exercise selecting text with native pointer coordinates.
            # Begin at the start of the first row and drag well past it.
            x("mousemove", "--window", win, 60, 41, "mousedown", 1,
              "mousemove", "--window", win, 370, 41, "mouseup", 1)
            type_text("done")
            saved(folder / "recovered.txt", b"done")
            key("ctrl+n")
            type_text("last")
            key("ctrl+q", "s")
            type_text("last.txt")
            key("Return")
            assert app.wait(timeout=4) == 0
            assert (folder / "last.txt").read_bytes() == b"last"
        finally:
            if app.poll() is None:
                app.kill()
                app.wait()
            log = app.stderr.read()
            if log:
                print(log)
            assert "leaked" not in log and "panic:" not in log


if __name__ == "__main__":
    if not os.environ.get("EDITZ_TEST_DISPLAY"):
        env = dict(os.environ, EDITZ_TEST_DISPLAY="yes", ZER0_BACKEND="x11")
        env.pop("WAYLAND_DISPLAY", None)
        icds = list(Path("/usr/share/vulkan/icd.d").glob("lvp_icd*.json"))
        if icds:
            env["VK_DRIVER_FILES"] = str(icds[0])
        subprocess.run(["xvfb-run", "-a", "-s", "-screen 0 1600x960x24",
                        "python3", "-B", str(Path(__file__).resolve())], env=env, check=True)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            run(Path(tmp))
        print("GUI checks passed")
