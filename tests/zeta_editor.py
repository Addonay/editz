"""Drive an isolated Editz build through a PTY with a fake Zed service.

Only the copy's network and keyring functions are overridden. The actual editor,
IPC, compression, token handling and key decoding run together.
"""
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import struct
import subprocess
import tempfile
import termios
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
FAKE = r'''
def request(path, auth, body, headers):
    if path.endswith("/me"):
        return 200, {}, encode(dict(
            organizations=[dict(id="a", is_personal=True)],
            plans_by_organization={"a": "zed_pro"},
            plan=dict(is_account_too_young=False, has_overdue_invoices=False,
                      usage=dict(edit_predictions=dict(used=1, limit={"limited": 99})))))
    if path.endswith("/llm_tokens"):
        return 200, {}, b'{"token":"short"}'
    if path.endswith("/v3"):
        try:
            from compression import zstd
            body = zstd.decompress(body)
        except ImportError:
            body = run("zstd", "-d", "-c", data=body)
    p = json.loads(body)
    with open(os.path.join(os.environ["HOME"], "requests"), "a") as out:
        print(json.dumps([path, p, headers]), file=out)
    if path.endswith("/v3"):
        text = p["cursor_excerpt"]
        if text.startswith("slow"):
            time.sleep(0.35)
        output = text
        if text.startswith("replace"):
            output = "corrected"
        elif "Hello, World!" in text:
            output = text.replace("World!", "{s}!").replace(".{}", ".{name}")
        elif text.startswith("jump"):
            output = text.replace("end", "done")
        elif text.startswith("many"):
            output = text.replace("old", "new")
        elif not text.startswith("alpha"):
            output = "alpha() +\n    beta();" + text
        return 200, {}, encode(dict(request_id="test", model_version="zeta-fixture-7", output=output,
                                    editable_range=dict(start=0, end=len(text.encode()))))
    return 200, {}, b'{}'

'''


LSP = r'''#!/usr/bin/python3 -I
import json, re, sys, pathlib

def send(msg):
    data = json.dumps(dict(msg, jsonrpc="2.0")).encode()
    sys.stdout.buffer.write(f"Content-Length: {len(data)}\r\n\r\n".encode() + data)
    sys.stdout.buffer.flush()

while True:
    line = sys.stdin.buffer.readline()
    if not line:
        break
    size = int(line.split(b":")[1])
    sys.stdin.buffer.readline()
    msg = json.loads(sys.stdin.buffer.read(size))
    method = msg.get("method")
    if method == "exit":
        break
    if method == "textDocument/didOpen":
        uri = msg["params"]["textDocument"]["uri"]
        if uri.endswith("/a.zig"):
            send(dict(method="textDocument/publishDiagnostics", params=dict(
                uri=uri, diagnostics=[dict(range=dict(start=dict(line=0, character=0),
                    end=dict(line=0, character=1)), message="A fixture diagnostic", severity=1)])))
    if "id" not in msg:
        continue
    res = None
    if method == "initialize":
        res = dict(capabilities=dict(completionProvider=dict(triggerCharacters=["."]),
                                     documentHighlightProvider=True, definitionProvider=True,
                                     typeDefinitionProvider=True))
    if method == "textDocument/completion":
        res = [dict(label="localSymbol", kind=6)]
    if method == "textDocument/documentHighlight":
        # Only on the first two lines, as if the rest was another scope.
        text = (pathlib.Path.cwd()/"a.zig").read_text().split("\n")
        res = [dict(range=dict(start=dict(line=i, character=m.start()), end=dict(line=i, character=m.end())))
               for i in range(2) for m in re.finditer(r"\bold\b", text[i])]
    if method == "textDocument/definition":
        res = [dict(uri=(pathlib.Path.cwd()/"dep.zig").as_uri(),
                    range=dict(start=dict(line=0,character=0),end=dict(line=0,character=1)))]
        lines = (pathlib.Path.cwd()/"a.zig").read_text().split("\n")
        at = msg["params"]["position"]
        word = re.match(r"\w*", lines[at["line"]][at["character"]:]).group() if at["line"] < len(lines) else ""
        # Names that say in which file and line they are.
        if m := re.fullmatch(r"(\w+)_(\d+)", word):
            name = dict(env=".env", ignored="ignored/x.zig", outside="../outside.zig").get(m[1], m[1] + ".zig")
            line = int(m[2])
            res = [dict(targetUri="file://" + str((pathlib.Path.cwd()/name).resolve()), targetRange=dict(start=dict(line=line,character=0),end=dict(line=line+9,character=0)),
                        targetSelectionRange=dict(start=dict(line=line,character=6),end=dict(line=line,character=7)))]
    if method == "textDocument/typeDefinition":
        res = [dict(uri=(pathlib.Path.cwd()/"kind.zig").as_uri(),
                    range=dict(start=dict(line=0,character=6),end=dict(line=0,character=7)))]
    send(dict(id=msg["id"], result=res))
'''


def tools(build, client):
    fake = build/"fake-curl"
    fake.write_text("#!/usr/bin/python3 -I\nimport sys, os, json, time, subprocess\n"
                    "def encode(obj): return json.dumps(obj).encode()\n"
                    "def run(*args, data): return subprocess.check_output(args,input=data)\n" + FAKE + r'''
headers = dict(x.split(": ",1) for x in open(sys.argv[sys.argv.index("-H")+1][1:]).read().splitlines())
url = next(arg for arg in sys.argv if arg.startswith("https:"))
path = url.removeprefix("https://cloud.zed.dev")
auth = headers.pop("Authorization")
assert auth == ("7 fake" if path.startswith("/client/") else "Bearer short")
status, h, body = request(path, auth, sys.stdin.buffer.read(), headers)
sys.stdout.buffer.write(b"HTTP/1.1 200 OK\r\n\r\n" + body)
''')
    fake.chmod(0o700)
    ring = build/"keyring"
    ring.write_text("""#!/bin/sh
if [ "$1" = lookup ]; then echo '["7","fake"]'; fi
""")
    ring.chmod(0o700)
    client.write_text(client.read_text().replace("/usr/bin/curl",str(fake))
                      .replace("/usr/bin/secret-tool",str(ring))
                      .replace("/usr/bin/xdg-open","/bin/false"))

class Harness(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        build = Path(cls.tmp.name)
        shutil.copytree(ROOT/"src", build/"src")
        tools(build, build/"src/zeta/cloud.zig")
        cls.exe = build/"editz"
        subprocess.run(["zig", "build-exe", "src/main.zig", "-femit-bin=editz"], cwd=build, check=True)

    def start(self, text="", name="a.txt", **settings):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)/"home"
        home.mkdir()
        self.log = home/"requests"
        self.path = home/name
        self.path.write_text(text)
        config = home/"editz"
        config.mkdir()
        defaults = dict(edit_prediction_provider="zed", git=False, lsp=False, side_open=False,
                        minimap=False, reopen=False)
        (config/"settings.json").write_text(json.dumps(dict(defaults, **settings)))
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.fd = master
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 32, 120, 0, 0))
        env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home),
                   XDG_STATE_HOME=str(home/"state"), TERM="xterm-256color")
        args = [self.exe, "--no-graphics", name]
        if settings.get("lsp"):
            server = home/"zls"
            server.write_text(LSP)
            server.chmod(0o700)
            env["PATH"] = str(home) + ":/usr/bin:/bin"
            (home/"dep.zig").write_text("pub const localSymbol = 5;")
            args.append("dep.zig")
        for file, content in getattr(self, "files", {}).items():
            (home/file).parent.mkdir(exist_ok=True)
            (home/file).write_text(content)
        if settings.get("git"):
            subprocess.run(["git", "init", "-q", home], check=True)
        self.app = subprocess.Popen(args, cwd=home, env=env,
                                    stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        self.addCleanup(self.stop)
        self.output = b""
        self.wait_for(b"\x1b[c")
        os.write(master, b"\x1b[?1;2c")
        self.wait_for(b"\x1b[?2026l")
        if settings.get("edit_prediction_provider", "zed") == "zed" and not settings.get("disable_ai"):
            self.wait_for(b"\x1b[>27u")  # the account is ready for modifier events
        self.read(0.1)

    def stop(self):
        try:
            if self.app.poll() is None:
                self.key(b"\x1b")
                self.key(b"\x11")
                if self.app.poll() is None:
                    self.key(b"d")
                self.app.wait(timeout=2)
            self.assertEqual(self.app.returncode, 0, self.output[-800:])
            self.assertNotIn(b"leaked", self.output)
        finally:
            if self.app.poll() is None:
                self.app.kill()
                self.app.wait()

    def read(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if not select.select([self.fd], [], [], max(0, end-time.monotonic()))[0]:
                return
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                return
            if not data:
                return
            self.output += data

    def wait_for(self, data):
        end = time.monotonic() + 3
        while data not in self.output and time.monotonic() < end:
            self.read(0.03)
        self.assertIn(data, self.output[-12000:])

    def key(self, data, seconds=0.12):
        self.output = b""
        os.write(self.fd, data)
        self.read(seconds)
        return re.sub(rb"\x1b\[[0-9;:?]*[a-zA-Z]", b"", self.output)

    def requests(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]


class Editor(Harness):
    def test_partial_save_and_undo(self):
        self.start()
        self.wait_for(b"alpha")
        self.assertNotIn(b"Tab to accept", self.output)
        self.assertIn(b"beta();", self.output)
        self.assertEqual(self.path.read_text(), "")
        self.key(b"\x1bk")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "alpha")
        self.key(b"\x1bj")
        self.key(b"\t")
        self.key(b"\x13", 0.4)
        self.assertEqual(self.path.read_text(), "alpha() +\n    beta();")
        self.assertTrue(any(path.endswith("/accept") for path, _, _ in self.requests()))
        self.key(b"\x1a")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "alpha() +\n")

    def test_explicit_and_menu(self):
        self.start("replace", show_edit_predictions=False)
        self.assertFalse(self.requests())
        self.assertIn(b"Sign out of Zed", self.key(b"\x1b[105;8u"))
        self.key(b"\x1b")
        self.key(b"\x1b\\")
        self.wait_for(b"corrected")
        path, body, headers = self.requests()[0]
        self.assertEqual(headers["X-Zed-Predict-Edits-Trigger"], "explicit")
        self.assertFalse(body["can_collect_data"])
        self.assertEqual(body["cursor_path"], "a.txt")
        self.key(b"\x1bl")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "corrected")

    def test_replacement_on_next_line(self):
        original = 'const name = "";\nstd.debug.print("Hello, World!", .{});\n}'
        self.start(original)
        self.wait_for(b"{s}")
        self.assertNotIn(b"Tab to accept", self.output)
        self.assertNotIn(b"Zeta \xc2\xb7 line", self.output)
        # Both changes stand inside of the line, without another one below.
        self.assertIn(b"{s}", self.output)
        self.assertNotIn(b"\x1b[4;8Hstd", self.output)
        self.assertEqual(self.path.read_text(), original)
        self.key(b"\t")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), original.replace("World!", "{s}!").replace(".{}", ".{name}"))

    def test_jump_before_accept(self):
        # In sight it is shown in place; further away Tab goes there first.
        self.start("jump\n2\n3\n4\nend" + "\n" * 3)
        self.wait_for(b"done")
        self.key(b"\t")
        self.key(b"\x13")
        self.assertIn("done", self.path.read_text())

    def test_jump_out_of_sight(self):
        self.start("jump\n" + "2\n" * 40 + "end")
        self.wait_for(b"42")
        self.key(b"\t")
        self.key(b"\x13")
        self.assertTrue(self.path.read_text().endswith("end"))
        self.key(b"\t")
        self.key(b"\x13")
        self.assertTrue(self.path.read_text().endswith("done"))

    def test_one_reply_many_places(self):
        text = "many\nold 1 2 3\n.\n.\n.\nold 4 5 6\n.\n.\n.\nold 7 8 9\n"
        self.start(text)
        self.wait_for(b"new")
        self.assertEqual(self.output.count(b"new"), 3)
        for i in range(1, 4):
            self.key(b"\t")
            self.key(b"\x13")
            self.assertEqual(self.path.read_text(), text.replace("old", "new", i))
            self.assertEqual(sum(p.endswith("/v3") for p, _, _ in self.requests()), 1 if i < 3 else 2)

    def test_stale_reply_dismiss_and_history(self):
        self.start("slow")
        self.key(b"x", 0.85)
        reqs = self.requests()
        self.assertEqual(len(reqs), 2, reqs)
        self.assertTrue(reqs[-1][1]["events"])
        self.key(b"\x1b")
        self.key(b"\t")
        self.key(b"\x13")
        self.assertNotIn("alpha", self.path.read_text())

    def test_menu_stays_open(self):
        self.start()
        self.wait_for(b"alpha")
        screen = self.key(b"\x1b[105;8u")
        self.assertIn(b"Eager",screen)
        self.assertIn(b"Subtle",screen)
        self.assertIn(b"Subtle",self.key(b"\x1b[C"))
        self.assertIn(b"Eager",self.key(b"\x1b[D"))
        self.key(b"\x1b[A")
        self.key(b"\r")
        self.assertIn(b"x", self.key(b"\r"))
        self.key(b"\x1b")

    def test_menu_clicks(self):
        self.start()
        self.wait_for(b"alpha")
        self.key(b"\x1b[105;8u")

        def click(x, y):
            return self.key(f"\x1b[<0;{x};{y}M\x1b[<0;{x};{y}m".encode())

        # Text menu starts on row 17, with one row of padding.
        self.assertIn(b"Subtle",click(108,25))
        self.assertIn(b"Eager",click(76,25))
        self.assertIn(b"x",click(74,24) + click(74,24))
        click(95,10)
        self.key(b"q")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "q")

    def test_exclusion(self):
        self.start("private", ".env.local")
        self.key(b"x")
        self.key(b"\x1b\\", 0.4)
        self.assertFalse(self.requests())

    def test_split_invalidates_pending(self):
        self.start("slow")
        self.key(b"\x1b[92;5u", 1.1)  # Ctrl+backslash
        self.assertGreaterEqual(len(self.requests()), 2)
        self.key(b"\x1bl")
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "alpha() +\n    beta();slow")

    def test_clear_does_not_send_another_request(self):
        self.start()
        self.wait_for(b"alpha")
        self.key(b"\x1b[105;8u")
        self.key(b"\x1b[B")
        self.key(b"\r", 0.5)
        for word in (b"Cleared", b"edit", b"history"):  # Spaces may be cursor moves.
            self.assertIn(word, self.output)
        self.assertEqual(len(self.requests()), 1)

    def test_notebook_cell(self):
        notebook = dict(nbformat=4, nbformat_minor=5, metadata={}, cells=[
            dict(cell_type="code", id="a", metadata={}, source=["replace"],
                 execution_count=None, outputs=[]),
            dict(cell_type="markdown", id="b", metadata={}, source=["unrelated"])])
        self.start(json.dumps(notebook), "a.ipynb")
        self.key(b"\r")
        self.wait_for(b"corrected")
        req = self.requests()[-1][1]
        self.assertEqual(req["cursor_excerpt"], "replace")
        self.assertNotIn("unrelated", str(req))
        self.key(b"\x1bl")
        self.key(b"\x13", 0.4)
        saved = json.loads(self.path.read_text())
        self.assertEqual("".join(saved["cells"][0]["source"]), "corrected")
        self.assertEqual("".join(saved["cells"][1]["source"]), "unrelated")

    def test_debounce(self):
        self.start(prediction_debounce=450)
        self.key(b"a", 0.05)
        self.key(b"b", 0.05)
        self.assertFalse(self.requests())
        self.key(b"c", 0.7)
        reqs = self.requests()
        self.assertEqual(len(reqs), 1)
        self.assertEqual(reqs[0][1]["cursor_excerpt"], "abc")

    def test_sign_in_and_out(self):
        self.start(edit_prediction_provider="none")
        self.assertFalse(self.requests())
        self.key(b"\x1b[105;8u")
        self.key(b"\r")
        self.wait_for(b"alpha")
        self.key(b"\x1b")
        self.key(b"\x1b[105;8u")
        self.key(b"\x1b[A" * 6)  # Skip separators, back to sign out.
        self.key(b"\r")
        self.wait_for(b"Signed out")
        self.key(b"xyz", 0.5)
        self.assertEqual(len(self.requests()), 1)

    def test_disabled(self):
        self.start("disabled", disable_ai=True)
        self.key(b"x", 0.5)
        self.assertFalse(self.requests())

    def related(self, text, files={}, git=False, **settings):
        """What is sent about other places after typing at the end of `text`."""
        self.files = dict({"kind.zig": "const Kind = u8;\n"}, **files)
        self.start(text, name="a.zig", lsp=True, git=git, **settings)
        self.key(b"\x1b[1;5F", 0.5)
        self.key(b" ", 0.8)
        last = self.requests()[-1][1]
        return {f["path"]: f["excerpts"] for f in last["related_files"]}

    def test_closed_files(self):
        body = "    step();\n" * 80
        far = "const first = 1;\n" + "\n// pad\n" * 9 + "fn long() void {\n" + body + "}\n"
        got = self.related("far_0; far_19;", files={"far.zig": far})
        self.assertEqual([e["text"] for e in got["far.zig"]], ["const first = 1;", "fn long() void {", "}"])
        self.assertEqual(got["far.zig"][1]["row_range"], dict(start=19, end=19))
        self.assertEqual(got["kind.zig"][0]["text"], "const Kind = u8;")
        self.assertIn(b"zeta-fixture-7", self.key(b"\x1b[105;8u", 0.3))
        self.key(b"\x1b")

    def test_closed_files_left_out(self):
        files = {".env": "SECRET=1\n", "ignored/x.zig": "const ignored = 1;\n", ".gitignore": "ignored/\n",
                 "../outside.zig": "const outside = 1;\n", "ok.zig": "const ok = 1;\n", "mine.zig": "const mine = 1;\n"}
        got = self.related("env_0; ignored_0; outside_0; mine_0; ok_0;", files=files, git=True,
                           prediction_disabled_globs=["mine.zig"])
        self.assertEqual(set(got), {"ok.zig", "kind.zig"})

    def test_closed_files_turned_off(self):
        got = self.related("ok_0; localSymbol;", files={"ok.zig": "const ok = 1;\n"}, prediction_context=False)
        self.assertEqual(set(got), {"dep.zig"})

    def test_language_server(self):
        self.start(name="a.zig", lsp=True, prediction_debounce=200)
        self.key(b"lo", 0.65)
        self.wait_for(b"localSymbol")
        self.assertIn(b"Alt+L", self.output)
        req = self.requests()[-1][1]
        self.assertEqual(req["active_buffer_diagnostics"][0]["message"], "A fixture diagnostic")
        self.assertEqual(req["related_files"][0]["path"], "dep.zig")
        self.key(b"\t", 0.5)
        self.key(b"\x13")
        self.assertEqual(self.path.read_text(), "localSymbol")
        req = self.requests()[-1]
        self.assertEqual(req[2]["X-Zed-Predict-Edits-Trigger"], "lsp_completion_accepted")

    def test_subtle(self):
        self.start(prediction_mode="subtle")
        self.assertNotIn(b"alpha", self.output)
        self.assertIn(b"alpha", self.key(b"\x1b[57443;3u"))
        self.key(b"\x1b[57443;1:3u")
        self.key(b"\x1bl")
        self.key(b"\x13")
        self.assertIn("alpha", self.path.read_text())


if __name__ == "__main__":
    unittest.main()
