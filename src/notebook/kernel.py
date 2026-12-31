"""Runs notebook cells for editz. Messages are JSON with a Content-Length
header, in both directions, over what used to be stdin and stdout."""
import ast, base64, io, json, os, signal, sys, threading, time, traceback

inp = os.fdopen(os.dup(0), "rb")
out = os.fdopen(os.dup(1), "wb")
null = os.open(os.devnull, os.O_RDWR)
os.dup2(null, 0)
lock = threading.Lock()
current = None


def send(method, **params):
    data = json.dumps({"method": method, "params": params}, default=str).encode("utf-8", "replace")
    with lock:
        out.write(b"Content-Length: %d\r\n\r\n" % len(data) + data)
        out.flush()


class Stream(io.TextIOBase):
    encoding = "utf-8"

    def __init__(self, name):
        self.label, self.held, self.last = name, [], 0.0

    def writable(self):
        return True

    def write(self, s):
        if not isinstance(s, str):
            raise TypeError("write() argument must be str")
        self.held.append(s)
        if time.monotonic() - self.last > 0.05:
            self.flush()
        return len(s)

    def flush(self):
        if self.held and current is not None:
            text, self.held = "".join(self.held), []
            self.last = time.monotonic()
            send("stream", id=current, name=self.label, text=text)


sys.stdout, sys.stderr = Stream("stdout"), Stream("stderr")


def watch():
    # A cell may run for hours; it must not outlive the editor.
    import select

    p = select.poll()
    p.register(inp.fileno(), 0)
    p.poll()
    os.killpg(0, signal.SIGKILL) if os.getpgrp() == os.getpid() else os._exit(0)


threading.Thread(target=watch, daemon=True).start()


def forward(fd, stream):
    # What other programs and C code print arrives through the real pipes.
    r, w = os.pipe()
    os.dup2(w, fd)
    os.close(w)

    def loop():
        while data := os.read(r, 65536):
            stream.write(data.decode("utf-8", "replace"))
            stream.flush()

    threading.Thread(target=loop, daemon=True).start()


forward(1, sys.stdout)
forward(2, sys.stderr)


def bundle(x):
    data = {}
    if hasattr(x, "_repr_mimebundle_"):
        try:
            b = x._repr_mimebundle_()
            data.update(b[0] if isinstance(b, tuple) else b or {})
        except Exception:
            pass
    for mime, name in (("image/png", "_repr_png_"), ("image/jpeg", "_repr_jpeg_"), ("image/svg+xml", "_repr_svg_"), ("text/html", "_repr_html_"), ("text/markdown", "_repr_markdown_"), ("text/latex", "_repr_latex_")):
        f = getattr(x, name, None)
        if mime in data or f is None or isinstance(x, type):
            continue
        try:
            v = f()
            v = v[0] if isinstance(v, tuple) else v
            if v is not None:
                data[mime] = v
        except Exception:
            pass
    data.setdefault("text/plain", repr(x))
    return {k: base64.b64encode(v).decode() if isinstance(v, bytes) else v for k, v in data.items()}


def display(*things, **_):
    sys.stdout.flush()
    for x in things:
        send("display", id=current, data=bundle(x))


def adopt():
    """IPython's own display functions only print outside IPython."""
    m = sys.modules.get("IPython.display") or sys.modules.get("IPython.core.display_functions")
    if m is None:
        return
    for name in ("IPython.display", "IPython.core.display_functions", "IPython.core.display"):
        x = sys.modules.get(name)
        if x is not None and getattr(x, "display", None) not in (None, display):
            x.display = display
    space["display"] = display


def figures():
    plt = sys.modules.get("matplotlib.pyplot")
    if plt is None:
        return
    for n in plt.get_fignums():
        b = io.BytesIO()
        fig = plt.figure(n)
        fig.savefig(b, format="png", dpi=fig.dpi, bbox_inches="tight")
        send("display", id=current, data={"image/png": base64.b64encode(b.getvalue()).decode(), "text/plain": repr(fig)})
    plt.close("all")


os.environ.setdefault("MPLBACKEND", "agg")
space = {"__name__": "__main__", "__builtins__": __builtins__, "display": display}
sys.path.insert(0, os.getcwd())


def shell(line):
    import subprocess

    p = subprocess.Popen(line, shell=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    for part in iter(lambda: p.stdout.read1(65536), b""):
        sys.stdout.write(part.decode("utf-8", "replace"))
    p.wait()


space["__shell"] = shell


def translate(code):
    lines = []
    for l in code.split("\n"):
        t = l.lstrip()
        pad = l[: len(l) - len(t)]
        if t.startswith("!"):
            l = pad + "__shell(%r)" % t[1:]
        elif t.startswith("%pip ") or t.startswith("%conda "):
            l = pad + "__shell(%r)" % ((sys.executable + " -m " if t[1] == "p" else "") + t[1:])
        elif t.startswith("%cd "):
            l = pad + "__import__('os').chdir(%r)" % os.path.expanduser(t[4:].strip())
        elif t.startswith("%matplotlib"):
            l = pad + "pass"
        lines.append(l)
    return "\n".join(lines)


def run(code, count):
    name = "<cell %d>" % count
    if "IPython" in code:
        try:
            import IPython.display
        except ImportError:
            pass
    adopt()
    try:
        try:
            tree = ast.parse(code, name)
        except SyntaxError:
            tree = None
        if tree is None:
            code = translate(code)
            tree = ast.parse(code, name)
        import linecache

        linecache.cache[name] = (len(code), None, code.splitlines(True), name)
        last = None
        quiet = code.rstrip().endswith(";")
        if tree.body and isinstance(tree.body[-1], ast.Expr) and not quiet:
            last = ast.Expression(tree.body.pop().value)
        flags = ast.PyCF_ALLOW_TOP_LEVEL_AWAIT
        go(compile(tree, name, "exec", flags=flags))
        if last is not None:
            v = go(compile(last, name, "eval", flags=flags))
            if v is not None:
                space["_"] = v
                sys.stdout.flush()
                send("result", id=current, count=count, data=bundle(v))
        figures()
        return True
    except BaseException as e:
        sys.stdout.flush()
        sys.stderr.flush()
        tb = e.__traceback__
        while tb is not None and tb.tb_frame.f_code.co_filename == run.__code__.co_filename:
            tb = tb.tb_next
        lines = "".join(traceback.format_exception(type(e), e, tb)).rstrip("\n").split("\n")
        send("error", id=current, ename=type(e).__name__, evalue=str(e), traceback=lines)
        return False


def go(code):
    v = eval(code, space)
    if code.co_flags & 0x80:  # it awaited something
        import asyncio

        global loop
        if "loop" not in globals():
            loop = asyncio.new_event_loop()
        return loop.run_until_complete(v)
    return v


def receive():
    size = 0
    while True:
        l = inp.readline()
        if not l:
            return None
        if l in (b"\r\n", b"\n"):
            break
        k, _, v = l.partition(b":")
        if k.lower() == b"content-length":
            size = int(v)
    return json.loads(inp.read(size))


count = 0
signal.signal(signal.SIGINT, signal.SIG_IGN)
send("ready", version=sys.version.split()[0], path=sys.executable)
skipping = False
while (m := receive()) is not None:
    if m.get("method") == "skip":
        skipping = False
    if skipping:
        continue
    if m.get("method") != "execute":
        if m.get("method") == "exit":
            break
        continue
    p = m["params"]
    count += 1
    current = p["id"]
    send("started", id=current)
    start = time.monotonic()
    signal.signal(signal.SIGINT, signal.default_int_handler)
    try:
        ok = run(p["code"], count)
        time.sleep(0.01)  # let the pipes empty
        sys.stdout.flush()
        sys.stderr.flush()
    except KeyboardInterrupt:
        ok = False
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    skipping = not ok
    send("done", id=current, count=count, ok=ok, seconds=time.monotonic() - start)
    current = None
