"""Updates from a stand-in for GitHub, reloading, and what a terminal gets back."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import pty
import shutil
import subprocess
import tarfile
import tempfile
import threading
import time
from unittest import mock

from window import Harness

NEW = "9.9.9"
OLD = re.search(r'\.version = "(.+?)"', (Path(__file__).resolve().parent.parent/"build.zig.zon").read_text())[1]


class GitHub(BaseHTTPRequestHandler):
    release = None
    archive = b""
    slow = False

    def do_GET(self):
        file = self.path == "/file"
        body = self.archive if file else json.dumps(self.release or {}).encode()
        self.send_response(200 if self.release else 404)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            for i in range(0, len(body), size := len(body) // 10 + 1):
                self.wfile.write(body[i:i + size])
                if file and self.slow:
                    time.sleep(0.2)
        except BrokenPipeError:
            pass

    def log_message(self, *args):
        pass


class Update(Harness):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.server_close)
        cls.addClassCleanup(cls.server.shutdown)
        cls.site = f"http://127.0.0.1:{cls.server.server_port}"
        builds = tempfile.TemporaryDirectory()
        cls.addClassCleanup(builds.cleanup)
        folders = [Path(builds.name)/kind for kind in ("new", "own", "old")]
        for folder in folders:
            folder.mkdir()
        with ThreadPoolExecutor(3) as pool:
            new, cls.own, cls.old = pool.map(cls.make, folders)
        with tarfile.open(Path(builds.name)/"new.tar.gz", "w:gz", compresslevel=1) as tar:
            tar.add(new, "editz")
        GitHub.archive = (Path(builds.name)/"new.tar.gz").read_bytes()
        with mock.patch.dict(os.environ, EDITZ_TEST_EXE=cls.old):
            super().setUpClass()

    @classmethod
    def patch(cls, build):
        update = build/"src/update.zig"
        text = update.read_text()
        for a, b in (("https://api.github.com/repos/Addonay/editz", cls.site), ('"=https"', '"=http"'),
                     ("const first = 5 *", "const first = 1 *")):
            assert text.count(a) == 1, a
            text = text.replace(a, b)
        update.write_text(text)
        recipe = build/"build.zig"
        recipe.write_text(recipe.read_text().replace("from GitHub\") orelse false", f"from GitHub\") orelse {str(build.name != 'own').lower()}"))
        if build.name == "new":
            zon = build/"build.zig.zon"
            zon.write_text(zon.read_text().replace(f'.version = "{OLD}"', f'.version = "{NEW}"'))

    def setUp(self):
        GitHub.release, GitHub.slow = None, False
        bin_dir = tempfile.TemporaryDirectory()
        self.addCleanup(bin_dir.cleanup)
        self.bin = Path(bin_dir.name)
        self.exe = str(self.bin/"editz")
        shutil.copy(self.old, self.exe)

    def offer(self, digest=None):
        name = f"editz-{NEW}-{os.uname().machine}-linux.tar.gz"
        GitHub.release = dict(tag_name="v" + NEW, assets=[dict(
            name=name, size=len(GitHub.archive), browser_download_url=self.site + "/file",
            digest="sha256:" + (digest or hashlib.sha256(GitHub.archive).hexdigest()))])

    def version(self):
        return subprocess.check_output([self.exe, "--version"], text=True).split()[1]

    def says(self, text, seconds=20):
        end = time.monotonic() + seconds
        while text not in self.screen():
            self.assertLess(time.monotonic(), end, f"{text!r} is not in {self.screen().decode()[-600:]}")
            self.read(0.05)

    def ask(self, command):
        self.key(b"\x10")
        self.key(command.encode())
        self.key(b"\r")

    def press(self, text):
        """Click on words in the bar at the bottom."""
        rows = self.screen().split(b"\n")[1:]
        y, row = next((i, r.decode()) for i, r in enumerate(rows) if text in r)
        width, height = (int(v) for v in self.x("getwindowgeometry", "--shell", self.win).split() if "=" in v
                         for k, v in [v.split("=")] if k in ("WIDTH", "HEIGHT"))
        self.click((row.index(text.decode()) + 3) * width // len(row), height - 10)

    def test_a_newer_version_is_fetched_and_taken_over(self):
        self.offer()
        GitHub.slow = True
        self.start("one\ntwo\nthree\n", reopen=False)
        self.key(b"\x1b[B")
        self.says(b"Downloading " + NEW.encode())
        self.says(b"Reload to update to " + NEW.encode())
        self.assertEqual(self.version(), NEW)
        self.assertEqual([p.name for p in self.bin.iterdir()], ["editz"])
        pid = self.app.pid
        self.press(b"Reload to update")
        self.says(b"Updated to " + NEW.encode())
        self.assertIsNone(self.app.poll())
        self.assertEqual(self.app.pid, pid)
        self.says(b"a.txt")
        self.says(b"2:1")
        self.assertEqual(list((self.home/"state/editz-gui").glob("reload-*")), [])
        self.win = self.x("search", "--sync", "--onlyvisible", "--pid", pid).splitlines()[-1]
        self.x("windowfocus", "--sync", self.win)

    def test_a_damaged_download_is_not_used(self):
        self.offer(digest="0" * 64)
        self.start("x")
        self.says(b"the download is damaged")
        self.assertEqual(self.version(), OLD)
        self.assertEqual([p.name for p in self.bin.iterdir()], ["editz"])

    def test_nothing_to_find(self):
        self.start("x")
        self.read(2)
        self.assertNotIn(b"No update", self.output)
        self.ask("check for updates")
        self.says(b"there is no release yet")

    def test_turned_off(self):
        self.offer()
        self.start("x", auto_update=False)
        self.read(2.5)
        self.assertEqual(self.version(), OLD)

    def test_an_own_build_is_left_alone(self):
        shutil.copy(self.own, self.exe)
        self.offer()
        self.start("x")
        self.read(2)
        self.assertNotIn(NEW.encode(), self.output)
        self.ask("check for updates")
        self.says(f"Editz {NEW} is available".encode())
        self.assertEqual(self.version(), OLD)

    def test_quitting_while_it_downloads(self):
        self.offer()
        GitHub.slow = True
        self.start("x")
        self.says(b"Downloading")
        self.key(b"\x11")
        self.app.wait(timeout=2)
        self.assertEqual(self.version(), OLD)
        self.assertEqual([p.name for p in self.bin.iterdir()], ["editz"])

    def test_reload_asks_about_unsaved_files_and_keeps_the_size(self):
        self.start("one\n")
        # No longer maximized; only then does its size count.
        self.x("mousemove", "--window", self.win, 800, 18, "click", "--repeat", 2, "--delay", 60, 1)
        self.until(lambda: "1360x796" in self.x("getwindowgeometry", self.win), "the window is still maximized")
        self.x("windowsize", "--sync", self.win, 900, 600)
        self.read(0.3)
        self.key(b"new ")
        self.ask("editz: reload")
        self.says(b"unsaved changes")
        self.key(b"\x1b")
        self.assertIsNone(self.app.poll())
        self.ask("editz: reload")
        self.output = b""
        self.key(b"s", 1)
        self.says(b"new one")
        self.assertEqual(self.path.read_text(), "new one\n")
        self.win = self.x("search", "--sync", "--onlyvisible", "--pid", self.app.pid).splitlines()[-1]
        self.x("windowfocus", "--sync", self.win)
        self.assertIn("Geometry: 900x600", self.x("getwindowgeometry", self.win))

    def test_a_terminal_is_given_back(self):
        self.start("x")  # For its folders.
        leader, follower = pty.openpty()
        began = time.monotonic()
        done = subprocess.run([self.exe, "-n", "a.txt"], cwd=self.home, env=self.app_env, stdin=follower, stdout=follower, stderr=follower, timeout=10)
        os.close(follower)
        self.assertEqual(done.returncode, 0)
        self.assertLess(time.monotonic() - began, 2)
        end = time.monotonic() + 8
        while True:
            others = [int(p) for p in subprocess.run(["pgrep", "-f", f"^{self.exe} --wait -n a.txt"], stdout=subprocess.PIPE, text=True).stdout.split()]
            if others:
                break
            self.assertLess(time.monotonic(), end)
            time.sleep(0.1)
        os.close(leader)  # The terminal is closed.
        time.sleep(1)
        for pid in others:
            self.assertTrue(self.x("search", "--sync", "--onlyvisible", "--pid", pid))
            os.kill(pid, 15)
