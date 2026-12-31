"""Exercise the Zig worker with fake system tools and a real loopback redirect."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from zeta_editor import ROOT, tools

BROWSER = r'''#!/usr/bin/python3 -I
import base64, http.client, subprocess, sys, urllib.parse, os
q = urllib.parse.parse_qs(urllib.parse.urlsplit(sys.argv[1]).query)
der = base64.urlsafe_b64decode(q["native_app_public_key"][0])
with os.fdopen(os.memfd_create("test"),"wb") as key:
    key.write(subprocess.check_output(["openssl","rsa","-RSAPublicKey_in","-inform","DER","-pubout"],input=der))
    key.flush()
    key.seek(0)
    fd = key.fileno()
    token = subprocess.check_output(["openssl","pkeyutl","-encrypt","-pubin","-inkey",f"/proc/self/fd/{fd}",
                                    "-pkeyopt","rsa_padding_mode:oaep","-pkeyopt","rsa_oaep_md:sha256"],
                                   pass_fds=(fd,),input=b"fake")
conn=http.client.HTTPConnection("127.0.0.1",int(q["native_app_port"][0]),timeout=4)
conn.request("GET","/?" + urllib.parse.urlencode(dict(user_id=7,access_token=base64.urlsafe_b64encode(token))))
assert conn.getresponse().status == 302
'''


class Worker(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        build = Path(tmp.name)
        shutil.copytree(ROOT/"src", build/"src")
        (build/"assets").symlink_to(ROOT/"assets")
        client = build/"src/zeta/cloud.zig"
        tools(build,client)
        browser = build/"browser"
        browser.write_text(BROWSER)
        browser.chmod(0o700)
        client.write_text(client.read_text().replace("/bin/false",str(browser)))
        (build/"keyring").write_text("""#!/bin/sh
case "$1" in
lookup) cat "$HOME/session";;
store) cat > "$HOME/session";;
clear) : > "$HOME/session";;
esac
""")
        curl = build/"fake-curl"
        code = curl.read_text().replace('{"a": "zed_pro"}','{"a": os.getenv("PLAN","zed_pro")}').replace(
            'status, h, body = request', '''if path.endswith("/llm_tokens"):
    with open(os.environ["HOME"]+"/tokens","a") as f: f.write("t")
if path.endswith("/v3"):
    if os.getenv("FAIL"):
        print("HTTP/1.1 " + os.environ["FAIL"] + " Error\\r\\n\\r\\n", end="")
        sys.exit()
    if open(os.environ["HOME"]+"/tokens").read()=="t":
        print("HTTP/1.1 401 Unauthorized\\r\\n\\r\\n", end="")
        sys.exit()
status, h, body = request''')
        curl.write_text(code)
        for name in ("build.zig", "build.zig.zon", "test_runner.zig"):
            shutil.copy(ROOT/name, build)
        (build/"zig-pkg").symlink_to(ROOT/"zig-pkg")
        cls.exe = build/"zig-out/bin/editz"
        subprocess.run(["zig","build","-Doptimize=debug","--cache-dir",ROOT/".zig-cache"],cwd=build,check=True)

    def worker(self, *methods, **env):
        with tempfile.TemporaryDirectory() as home:
            session = Path(home)/"session"
            if methods[0] != "login":
                session.write_text('["7","fake"]')
            packets = bytearray()
            for method in methods:
                body = json.dumps(dict(method=method,params=dict(input=dict(
                    cursor_excerpt="replace",can_collect_data=True,repo_url="private")))).encode()
                packets.extend(f"Content-Length: {len(body)}\r\n\r\n".encode()+body)
            r = subprocess.run([self.exe,"--zeta-worker"],env=dict(os.environ,HOME=home,**env),
                               input=packets,capture_output=True,check=True,timeout=12)
            replies = [json.loads(line) for line in r.stdout.split(b"\r\n\r\n")[1:]
                       for line in [line.split(b"Content-Length: ")[0]]]
            self.assertNotIn(b"fake", r.stdout)
            if "predict" in methods and not env:
                self.assertEqual((Path(home)/"tokens").read_text(),"tt")
                _, prompt, headers = json.loads((Path(home)/"requests").read_text())
                self.assertFalse(prompt["can_collect_data"])
                self.assertNotIn("repo_url",prompt)
                self.assertEqual(headers["Content-Encoding"],"zstd")
            return replies

    def test_encrypted_callback_and_keyring(self):
        login, restore, logout = self.worker("login","restore","logout")
        self.assertTrue(login["ready"] and restore["ready"])
        self.assertFalse(logout["signed"])

    def test_refresh(self):
        self.assertEqual(self.worker("restore","predict")[-1]["prediction"]["output"],"corrected")

    def test_plan(self):
        self.assertFalse(self.worker("restore",PLAN="zed_free")[0]["ready"])

    def test_timeout(self):
        self.assertTrue(self.worker("restore","predict",FAIL="408")[-1]["timeout"])


if __name__=="__main__":
    unittest.main()
