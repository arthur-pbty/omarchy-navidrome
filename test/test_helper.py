"""Network and cache limits of bin/navidrome-daemon, against local fake servers."""
import http.server
import importlib.machinery
import importlib.util
import os
import sys
import tempfile
import threading
import time

tmp = tempfile.mkdtemp(prefix="navidrome-test-")
os.environ.update(XDG_CACHE_HOME=tmp, XDG_CONFIG_HOME=tmp, XDG_STATE_HOME=tmp, XDG_RUNTIME_DIR=tmp)
sys.dont_write_bytecode = True
path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin", "navidrome-daemon")
loader = importlib.machinery.SourceFileLoader("navidrome_daemon", path)
spec = importlib.util.spec_from_loader("navidrome_daemon", loader)
nd = importlib.util.module_from_spec(spec)
loader.exec_module(nd)


class Slow(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path.startswith("/headers"):
            # Never finishes its headers: one byte at a time.
            self.wfile.write(b"HTTP/1.1 200 OK\r\nX-Slow: ")
            for _ in range(100):
                self.wfile.write(b"a")
                self.wfile.flush()
                time.sleep(0.1)
            return
        if self.path.startswith("/redirect"):
            self.send_response(302)
            self.send_header("Location", "/body")
            self.end_headers()
            return
        if self.path.startswith("/big"):
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.end_headers()
            self.wfile.write(b"x" * 5000)
            return
        if self.path.startswith("/ok"):
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.end_headers()
            self.wfile.write(b"x" * 100)
            return
        self.send_response(200)
        self.end_headers()
        for _ in range(100):                    # body drips forever
            try:
                self.wfile.write(b"x")
                self.wfile.flush()
            except OSError:
                return
            time.sleep(0.1)


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d" % srv.server_port
api = nd.Subsonic(base, "u", "p")


def expect(code, fn, max_seconds):
    start = time.monotonic()
    try:
        fn()
    except nd.ApiError as err:
        took = time.monotonic() - start
        assert err.code == code, (err.code, err.message)
        assert took < max_seconds, "took %.1f s" % took
        return
    raise AssertionError("no error")


# A dripping server is cut at the deadline, in the body, the headers and after a redirect.
expect("network", lambda: api.fetch(base + "/body", 10 ** 6, 1), 3)
expect("network", lambda: api.fetch(base + "/headers", 10 ** 6, 1), 3)
expect("network", lambda: api.fetch(base + "/redirect", 10 ** 6, 1), 3)
expect("tooBig", lambda: api.fetch(base + "/big", 1000, 5, want_image=True), 3)
expect("badUrl", lambda: api.fetch("file:///etc/passwd", 1000, 5), 1)
assert len(api.fetch(base + "/ok", 1000, 5, want_image=True)) == 100

# The cover cache stays under its limit while covers keep arriving.
nd.COVER_CACHE_LIMIT = 20000
app = nd.App()
cache = os.path.join(nd.CACHE_DIR, "host")
for i in range(40):
    data = api.fetch(base + "/big", 10000, 5, want_image=True)
    os.makedirs(cache, exist_ok=True)
    with open(os.path.join(cache, "%d.img" % i), "wb") as fh:
        fh.write(data)
    app.add_to_cache(len(data))
total = sum(os.path.getsize(os.path.join(cache, n)) for n in os.listdir(cache))
assert total <= nd.COVER_CACHE_LIMIT, total

# Requests beyond the cap are refused at once instead of piling up.
replies = []


class Probe:
    def send(self, obj):
        replies.append(obj)


gate = threading.Event()
app.c_wait = lambda msg: gate.wait(10)
for i in range(nd.MAX_PENDING + 5):
    app.handle({"id": i, "cmd": "wait"}, Probe())
time.sleep(0.2)
assert sum(1 for r in replies if r.get("error") == "busy") == 5, replies[-5:]
gate.set()
print("helper ok")
os._exit(0)
