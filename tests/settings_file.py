"""What is written in settings.json: suggestions there, and formatters."""
import json
import re
import unittest

from window import Harness

SERVER = r'''#!/usr/bin/env python3
import json, re, sys
texts = {}
def send(**m):
    b = json.dumps(dict(jsonrpc="2.0", **m)).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.flush()
def whole(new):
    return dict(range=dict(start=dict(line=0, character=0), end=dict(line=999, character=0)), newText=new)
def problems(uri):
    d = [dict(range=dict(start=dict(line=n, character=6), end=dict(line=n, character=11)), severity=1, source="zls",
              message="unused local constant") for n, l in enumerate(texts[uri].split("\n")) if l.startswith("const extra")]
    send(method="textDocument/publishDiagnostics", params=dict(uri=uri, diagnostics=d))
while line := sys.stdin.buffer.readline():
    size = int(line.split(b":")[1]); sys.stdin.buffer.readline()
    m = json.loads(sys.stdin.buffer.read(size)); p = m.get("params") or {}; k = m.get("method")
    uri = (p.get("textDocument") or {}).get("uri") if isinstance(p, dict) else None
    if k == "initialize":
        r = dict(capabilities=dict(textDocumentSync=1, documentFormattingProvider=True, hoverProvider=True, completionProvider={},
                                   codeActionProvider=dict(resolveProvider=True)))
    elif k == "textDocument/didOpen":
        texts[uri] = p["textDocument"]["text"]; problems(uri); continue
    elif k == "textDocument/didChange":
        texts[uri] = p["contentChanges"][-1]["text"]; problems(uri); continue
    elif k == "textDocument/formatting":
        r = [whole(re.sub(" +", " ", texts[uri]))]
    elif k == "textDocument/completion":
        r = [dict(label="main", kind=15, detail="pub fn main() void", insertText="pub fn main() void {$0}", insertTextFormat=2)]
    elif k == "textDocument/hover":
        r = dict(contents=dict(kind="markdown", value="All about it"))
    elif k == "textDocument/codeAction":
        r = [dict(title="Sort", kind="source.organizeImports", data=uri)] if p["context"].get("only") == ["source.organizeImports"] else []
    elif k == "codeAction/resolve":
        r = dict(p, edit=dict(changes={p["data"]: [whole("".join(sorted(texts[p["data"]].splitlines(True))))]}))
    elif "id" in m: r = None
    else: continue
    if "id" in m: send(id=m["id"], result=r)
'''


class SettingsFile(Harness):
    def prepare(self, settings):
        if settings.get("lsp"):
            server = self.home/"bin/zls"
            server.parent.mkdir()
            server.write_text(SERVER)
            server.chmod(0o700)
            self.app_env["PATH"] = f"{server.parent}:{self.app_env['PATH']}"

    @property
    def own(self):
        return self.home/"config/editz-gui/settings.json"

    def saved(self, expected):
        self.key(b"\x13")
        self.until(lambda: self.path.read_text() == expected, f"expected {expected!r}, got {self.path.read_text()!r}")

    def open_settings(self, text):
        self.own.write_text(text)
        self.key(b"\x10", 0.3)
        self.key(b"open settings file\r", 0.5)
        # On a busy computer the list may still be open.
        self.until(lambda: "settings.json" in self.x("getwindowname", self.win), "the file did not open")
        self.read(0.5)

    def test_suggestions_at_every_depth(self):
        self.start("text")
        self.open_settings('{\n    // Mine\n    "code_size": 16\n}\n')
        self.key(b"\x1b[B" * 2 + b"\x1b[F\r", 0.2)
        # The comma that is missing before the new name comes with it.
        self.key(b'"', 0.4)
        self.assertIn(b"autosave_delay", self.screen())
        self.assertNotIn(b"code_size\x01", self.screen())
        self.key(b"lang", 0.4)
        self.key(b"\r", 0.4)
        # Nothing shows before something is written.
        self.assertNotIn(b"JavaScript", self.screen())
        self.key(b'"', 0.4)
        self.assertIn(b"JavaScript", self.screen())
        self.key(b"pyth\r", 0.4)
        self.assertNotIn(b"format_on_save", self.screen())
        self.key(b'"formatter', 0.3)
        self.key(b"\r", 0.4)
        self.assertNotIn(b"prettier", self.screen())
        self.key(b"exter\r", 0.4)
        self.key(b'"comm\r', 0.4)
        self.key(b"black\x13", 0.5)
        self.assertEqual(self.own.read_text(), """{
    // Mine
    "code_size": 16,
    "languages": {
        "Python": {
            "formatter": {
                "external": {
                    "command": "black"
                }
            }
        }
    }
}
""")

    def test_values(self):
        self.start("text")
        self.open_settings('{\n    "cursor": "bar",\n    "code_size": 16\n}\n')
        self.key(b"\x1b[B\x1b[F\x1b[D\x1b[D\x7f\x7f\x7f", 0.2)
        self.key(b"b", 0.4)
        self.assertIn(b"lock\x01", self.screen())
        self.key(b"l\r", 0.3)
        self.key(b"\x13", 0.4)
        self.assertEqual(json.loads(self.own.read_text())["cursor"], "block")

    def test_names_are_explained(self):
        self.start("text")
        self.open_settings('{\n    "cursor": "bar",\n    "formatter": "auto",\n    "side_open": false\n}\n')
        self.x("mousemove", "--window", self.win, 130, 96)
        self.wait_for(b"prettier")
        self.key(b"\x1b", 0.3)
        self.assertNotIn(b"prettier", self.screen())
        self.key(b"\x1b[B" * 2 + b"\x1b[H\x1b[C\x1b[C\x1bk", 0.4)
        self.assertIn(b"prettier", self.screen())

    def test_quotes_come_with_a_name(self):
        self.start("text")
        self.open_settings("{\n}\n")
        self.key(b"\x1b[F\r", 0.2)
        self.key(b'"cursor', 0.3)
        self.key(b"\r", 0.4)
        self.assertIn(b"underline", self.screen())
        self.key(b"blo\r\x13", 0.5)
        self.assertEqual(json.loads(self.own.read_text()), {"cursor": "block"})

    def test_the_window_leaves_the_rest_alone(self):
        self.start("text", name="a.zig")
        self.own.write_text('{\n    // Mine\n    "side_open": false, // no room\n    "lsp": false,\n    "own": [1]\n}\n')
        self.key(b"\x1b[44;5u", 0.4)
        self.key(b"blinking", 0.3)
        self.key(b"\x1b[B\r", 0.3)
        self.until(lambda: '"blink": ' in self.own.read_text(), self.own.read_text())
        text = self.own.read_text()
        for part in ("// Mine", "// no room", '"own": [1]'):
            self.assertIn(part, text)

    def test_edit_in_file(self):
        self.start("text", name="a.zig")
        self.key(b"\x1b[44;5u", 0.4)
        self.key(b"formatters, indentation", 0.4)
        self.click_text(b"Edit in settings.json", last=True)
        self.read(0.5)
        self.assertIn("settings.json", self.x("getwindowname", self.win))
        self.assertNotIn(b"tab_size", self.screen())
        self.key(b'"tab_s', 0.4)
        self.key(b"\r7\x13", 0.5)
        self.assertEqual(json.loads(self.own.read_text())["languages"], {"Zig": {"tab_size": 7}})

    def test_a_program_formats(self):
        sed = {"external": {"command": "sed", "arguments": ["s/bad/good/"]}}
        self.start("bad\nbad\n", name="a.zig", languages={"Zig": {"formatter": sed, "format_on_save": True}})
        self.saved("good\ngood\n")
        # In one step, which can be undone.
        self.key(b"\x1a", 0.2)
        self.assertIn(b"bad", self.screen())

    def test_a_program_fails(self):
        self.start("text\n", name="a.zig", format_on_save=True, formatter={"external": {"command": "sh", "arguments": ["-c", "cat >/dev/null; echo line 3 is odd >&2; exit 1"]}})
        self.key(b"x", 0.2)
        self.saved("xtext\n")
        self.read(0.4)
        self.assertIn(b"line 3 is odd", self.screen())

    def test_several_in_turn(self):
        self.start("b  =  2\na  =  1\n", name="a.zig", lsp=True, format_on_save=True,
                   formatter=["language_server", {"code_action": "source.organizeImports"},
                              {"external": {"command": "sed", "arguments": ["s/$/;/"]}}])
        self.read(0.5)
        self.saved("a = 1;\nb = 2;\n")

    def test_a_whole_word_can_be_completed(self):
        self.start("", name="a.zig", lsp=True)
        self.read(0.5)
        for c in b"main":
            self.key(bytes([c]), 0.3)
            self.until(lambda: b"pub fn main() void" in self.screen(), "it was not suggested")
        self.key(b"\r", 0.3)
        self.saved("pub fn main() void {}")

    def test_problem_has_its_own_card(self):
        self.start("const extra = 1;\n", name="a.zig", lsp=True)
        self.key(b"\x1b[C" * 8, 0.8)
        self.key(b"\x1bk", 0.8)
        screen = self.screen()
        self.assertIn(b"All ", screen)
        x, y = re.findall(rb"\(zls\)\x01(\d+),(\d+)", screen)[-1]
        self.x("mousemove", "--window", self.win, int(x) + 43, int(y) - 6, "click", 1)
        self.read(0.3)
        self.key(b"\x1b\x1b[1;5F\x16", 0.4)
        self.saved("const extra = 1;\nunused local constant")

    def test_servers_are_in_a_table(self):
        self.start("const extra = 1;\n", name="a.zig", lsp=True)
        self.read(0.5)
        self.key(b"\x10", 0.3)
        self.key(b"language servers\r", 0.5)
        for s in (b"1 server, ", b"Memory", b"Problems", b"zls", b"Zig", b"Restart all"):
            self.assertIn(s, self.screen())
        # The server of the file is picked, so letters go to it.
        self.key(b"s", 0.3)
        self.until(lambda: b"Stopped" in self.screen(), "it did not stop")
        self.key(b"r", 0.5)
        self.until(lambda: b"Stopped" not in self.screen(), "it did not start")
        self.key(b"\x1b", 0.3)
        self.assertNotIn(b"Restart all", self.screen())

    def test_problem_is_in_the_status_bar(self):
        self.start("const extra = 1;\nconst b = 2;\n", name="a.zig", lsp=True, inline_errors="off")
        self.read(0.8)
        said = b"unused local constant"
        self.assertNotIn(said, self.screen())
        self.key(b"\x1b[C" * 8, 0.4)
        self.until(lambda: said in self.screen(), "the status bar does not say it")
        self.key(b"\x1b[F\x1b[B", 0.4)
        self.until(lambda: said not in self.screen(), "it is still there")

    def test_log(self):
        self.start("const extra = 1;\n", name="a.zig", lsp=True)
        self.read(0.8)
        log = self.home/"state/editz-gui/editz.log"
        self.assertEqual(log.stat().st_mode & 0o777, 0o600)
        text = log.read_text()
        for s in (" starts in ", "a.zig: Zig, 17 bytes", "[lsp] zls starts", "[lsp] zls is ready", "The first picture"):
            self.assertIn(s, text)
        self.assertNotIn("const extra", text)
        self.key(b"\x10", 0.3)
        self.key(b"open log\r", 0.6)
        self.assertIn(b"zls is ready", self.screen())
        # It follows the file.
        with log.open("a") as f: f.write("2026-12-31T00:00:00+00:00 WARN  1 [test] something new\n")
        self.until(lambda: b"something new" in self.screen(), "the new line is not shown")


if __name__ == "__main__":
    unittest.main()
