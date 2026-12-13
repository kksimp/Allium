"""The v1 acceptance suite (docs/v1-spec.md section 8): "replaces nginx on day one".

For each reference nginx configuration in tests/nginx/, this script writes a copy whose ports, paths and
upstream addresses point at a scratch directory and local test servers, then runs the same requests against

  nginx    the copy, served by a real nginx (and a real PHP-FPM for config 4),
  allium   the copy converted by `allium import` (which must convert every directive), served by Allium, and
  example  the hand-written Allium config for the same site in examples/, served by Allium,

and checks each response's status, headers and body. The expectations are written once, from nginx's
documented behaviour; a server passes when it meets all of them. A few checks pin down an accident of the
nginx config rather than what the site wants (nginx drops the server's add_header in a location that has its
own); `allium import` must keep those, while the hand-written examples need not. Run it through
tests/nginx/run.sh.

Only the Python standard library is used. Usage:

  acceptance.py --server nginx|allium|example [--allium PATH] [--nginx PATH] [--keep] [CONFIG...]

CONFIG is a number 1 to 5 (default: all). Prints one line per failed check and a summary; exit 1 on any failure.
"""

import argparse
import base64
import gzip
import hashlib
import http.client
import json
import os
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
from email.utils import parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CONFIGS = {
    1: "1-static-https.conf",
    2: "2-spa-api.conf",
    3: "3-proxy-balance-ws.conf",
    4: "4-php-fpm.conf",
    5: "5-stream-ratelimit.conf",
}

for var in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
    os.environ.pop(var, None)


def free_port():
    """A port below the kernel's ephemeral range that nothing listens on (TCP and UDP)."""
    import random

    while True:
        p = random.randint(20000, 32000)
        ok = True
        for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
            s = socket.socket(socket.AF_INET, kind)
            try:
                s.bind(("127.0.0.1", p))
            except OSError:
                ok = False
            finally:
                s.close()
        if ok:
            return p


def has_ipv6():
    try:
        s = socket.socket(socket.AF_INET6)
        s.bind(("::1", 0))
        s.close()
        return True
    except OSError:
        return False


# ---------------------------------------------------------------- test servers


class Backend:
    """An HTTP/1.1 backend that answers with a JSON echo of the request, and echoes WebSocket messages."""

    def __init__(self, name):
        self.name = name
        self.port = free_port()
        backend = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def setup(self):
                super().setup()
                with backend.lock:
                    backend.conns.add(self.connection)

            def finish(self):
                with backend.lock:
                    backend.conns.discard(self.connection)
                try:
                    super().finish()
                except OSError:
                    pass

            def handle_any(self):
                if self.headers.get("Upgrade", "").lower() == "websocket":
                    return self.websocket()
                n = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(n) if n else b""
                if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
                    body = read_chunked(self.rfile)
                headers = {}
                for k, v in self.headers.items():
                    headers.setdefault(k.lower(), v)
                out = json.dumps(
                    {
                        "backend": backend.name,
                        "method": self.command,
                        "path": self.path,
                        "headers": headers,
                        "body": body.decode("latin-1"),
                    }
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(out)))
                self.send_header("X-Backend", backend.name)
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(out)

            do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = handle_any

            def websocket(self):
                key = self.headers.get("Sec-WebSocket-Key", "")
                accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()
                self.send_response(101)
                self.send_header("Upgrade", "websocket")
                self.send_header("Connection", "Upgrade")
                self.send_header("Sec-WebSocket-Accept", accept)
                self.send_header("X-Backend", backend.name)
                self.end_headers()
                self.wfile.flush()
                while True:
                    frame = ws_read(self.rfile)
                    if frame is None:
                        return
                    op, data = frame
                    if op == 8:
                        ws_write(self.wfile, 8, data, mask=False)
                        return
                    ws_write(self.wfile, op, backend.name.encode() + b":" + data, mask=False)

        self.lock = threading.Lock()
        self.conns = set()
        self.server = ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        self.server.handle_error = lambda *a: None
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        """Stops listening and drops every open connection, as a crashed backend would."""
        self.server.shutdown()
        self.server.server_close()
        with self.lock:
            for c in list(self.conns):
                try:
                    c.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass


def read_chunked(f):
    out = b""
    while True:
        size = int(f.readline().split(b";")[0].strip(), 16)
        if size == 0:
            f.readline()
            return out
        out += f.read(size)
        f.readline()


WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def ws_read(f):
    head = f.read(2)
    if len(head) < 2:
        return None
    op = head[0] & 0x0F
    n = head[1] & 0x7F
    masked = head[1] & 0x80
    if n == 126:
        n = struct.unpack(">H", f.read(2))[0]
    elif n == 127:
        n = struct.unpack(">Q", f.read(8))[0]
    mask = f.read(4) if masked else b"\0\0\0\0"
    data = bytes(b ^ mask[i % 4] for i, b in enumerate(f.read(n)))
    return op, data


def ws_write(f, op, data, mask):
    head = bytes([0x80 | op])
    m = 0x80 if mask else 0
    if len(data) < 126:
        head += bytes([m | len(data)])
    else:
        head += bytes([m | 126]) + struct.pack(">H", len(data))
    if mask:
        key = os.urandom(4)
        head += key
        data = bytes(b ^ key[i % 4] for i, b in enumerate(data))
    f.write(head + data)
    f.flush()


class TcpEcho:
    """A plain TCP server that sends back what it reads, prefixed with "echo:"."""

    def __init__(self):
        self.port = free_port()
        self.sock = socket.socket()
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", self.port))
        self.sock.listen(16)
        threading.Thread(target=self.loop, daemon=True).start()

    def loop(self):
        while True:
            try:
                c, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self.serve, args=(c,), daemon=True).start()

    def serve(self, c):
        with c:
            while True:
                data = c.recv(65536)
                if not data:
                    return
                c.sendall(b"echo:" + data)

    def stop(self):
        self.sock.close()


class UdpEcho:
    """A UDP server that answers each datagram with "udp:" and the datagram."""

    def __init__(self):
        self.port = free_port()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", self.port))
        threading.Thread(target=self.loop, daemon=True).start()

    def loop(self):
        while True:
            try:
                data, addr = self.sock.recvfrom(65536)
            except OSError:
                return
            self.sock.sendto(b"udp:" + data, addr)

    def stop(self):
        self.sock.close()


# ---------------------------------------------------------------- client


class Response:
    def __init__(self, status, headers, body):
        self.status = status
        self.headers = headers  # list of (lowercase name, value)
        self.body = body

    def all(self, name):
        return [v for k, v in self.headers if k == name.lower()]

    def header(self, name):
        vals = self.all(name)
        return ", ".join(vals) if vals else None

    def text(self):
        body = self.body
        if self.header("content-encoding") == "gzip":
            body = gzip.decompress(body)
        return body.decode("utf-8", "replace")

    def json(self):
        return json.loads(self.text())


class Client:
    def __init__(self, ca):
        self.ca = ca

    def tls_context(self, alpn=("http/1.1",), version=None):
        ctx = ssl.create_default_context(cafile=self.ca)
        ctx.set_alpn_protocols(list(alpn))
        if version is not None:
            ctx.minimum_version = version
            ctx.maximum_version = version
        return ctx

    def request(self, port, host, path, method="GET", headers=None, body=None, tls=False, timeout=10):
        h = {"Host": host if port in (80, 443) else host}
        h.update(headers or {})
        if tls:
            conn = http.client.HTTPSConnection("127.0.0.1", port, timeout=timeout, context=self.tls_context())
            conn._tunnel_host = None
            # SNI and certificate checks use the site's name, not 127.0.0.1.
            conn.host = "127.0.0.1"
            sock = socket.create_connection(("127.0.0.1", port), timeout=timeout)
            conn.sock = self.tls_context().wrap_socket(sock, server_hostname=host)
        else:
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
        try:
            conn.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
            for k, v in h.items():
                conn.putheader(k, v)
            if body is not None:
                conn.putheader("Content-Length", str(len(body)))
            conn.endheaders()
            if body is not None:
                try:
                    conn.send(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            r = conn.getresponse()
            data = r.read() if method != "HEAD" else b""
            return Response(r.status, [(k.lower(), v) for k, v in r.getheaders()], data)
        finally:
            conn.close()

    def alpn(self, port, host, protos):
        sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        with self.tls_context(alpn=protos).wrap_socket(sock, server_hostname=host) as s:
            return s.selected_alpn_protocol()

    def tls_version_ok(self, port, host, version):
        ctx = self.tls_context(version=version)
        try:
            sock = socket.create_connection(("127.0.0.1", port), timeout=10)
            with ctx.wrap_socket(sock, server_hostname=host) as s:
                return s.version()
        except (ssl.SSLError, OSError):
            return None


# ---------------------------------------------------------------- checks


class Run:
    def __init__(self, server, config):
        self.server = server
        self.config = config
        # Whether the checks that pin an accident of the nginx config apply (not to the hand-written examples).
        self.quirks = server != "example"
        self.failures = []
        self.checks = 0

    def check(self, name, ok, detail=""):
        self.checks += 1
        if not ok:
            self.failures.append(f"{self.server} config {self.config}: {name}" + (f": {detail}" if detail else ""))
        return ok

    def eq(self, name, got, want):
        return self.check(name, got == want, f"got {got!r}, want {want!r}")

    def resp(self, name, r, status=None, headers=None, absent=(), body=None, contains=None):
        """Checks one response. headers maps a name to its value (several values join with ", ")."""
        if r is None:
            return self.check(name, False, "no response")
        ok = True
        if status is not None:
            ok &= self.eq(f"{name}: status", r.status, status)
        for k, v in (headers or {}).items():
            got = r.header(k)
            if k.lower() == "content-type" and got is not None and ";" not in v:
                # A charset parameter is not compared: nginx sends none unless `charset` is set.
                got = got.split(";")[0].strip()
            ok &= self.eq(f"{name}: {k}", got, v)
        for k in absent:
            ok &= self.check(f"{name}: no {k}", r.header(k) is None, f"got {r.header(k)!r}")
        if body is not None:
            ok &= self.eq(f"{name}: body", r.text(), body)
        if contains is not None:
            ok &= self.check(f"{name}: body has {contains!r}", contains in r.text(), f"body {r.text()[:200]!r}")
        return ok

    def expires(self, name, r, seconds):
        """Cache-Control has max-age=SECONDS, and Expires is the response's Date plus SECONDS."""
        cc = r.header("cache-control") or ""
        self.check(f"{name}: Cache-Control max-age", f"max-age={seconds}" in cc, f"got {cc!r}")
        try:
            exp = parsedate_to_datetime(r.header("expires"))
            date = parsedate_to_datetime(r.header("date"))
            self.check(f"{name}: Expires", abs((exp - date).total_seconds() - seconds) <= 2, f"{exp} vs {date}")
        except (TypeError, ValueError):
            self.check(f"{name}: Expires", False, f"Expires {r.header('expires')!r}, Date {r.header('date')!r}")

    def attempt(self, name, fn):
        try:
            return fn()
        except Exception as e:  # a refused connection or a timeout is a failed check, not a crash
            self.check(name, False, f"{type(e).__name__}: {e}")
            return None


# ---------------------------------------------------------------- the five suites
#
# Each suite gets the scratch layout (env) and checks responses. The expectations are nginx's behaviour for
# the reference configuration, as documented; the suite must pass on nginx first.


def suite_1(t, env, c):
    """Static site with HTTPS, a www redirect and caching headers."""
    http, https = env["port80"], env["port443"]
    g = lambda *a, **k: t.attempt(a[2] if len(a) > 2 else "request", lambda: c.request(*a, **k))

    r = g(http, "example.com", "/about?x=1")
    t.resp("http apex goes to https", r, 301, {"Location": "https://example.com/about?x=1"})
    r = g(http, "www.example.com", "/")
    if t.quirks:
        t.resp("http www goes to https apex", r, 301, {"Location": "https://example.com/"})
    elif t.resp("http www goes to https", r, 301):
        # Automatic HTTPS goes to the same name first; the www redirect follows over HTTPS.
        loc = r.header("location")
        t.check("http www: Location", loc in ("https://example.com/", "https://www.example.com/"), f"got {loc!r}")
    r = g(https, "www.example.com", "/a/b?c", tls=True)
    t.resp("https www goes to apex", r, 301, {"Location": "https://example.com/a/b?c"})

    index = env["files"]["srv/example.com/index.html"]
    r = g(https, "example.com", "/", tls=True)
    t.resp("index", r, 200, {"Strict-Transport-Security": "max-age=31536000", "Content-Type": "text/html"},
           body=index)
    r = g(https, "example.com", "/index.html", method="HEAD", tls=True)
    t.resp("HEAD index", r, 200, {"Content-Length": str(len(index.encode()))})

    css = env["files"]["srv/example.com/assets/app.css"]
    r = g(https, "example.com", "/assets/app.css", tls=True)
    # nginx sends no HSTS here: a location's add_header replaces all of the server's.
    if t.resp("asset", r, 200, {"Content-Type": "text/css", "Cache-Control": "max-age=2592000, public, immutable"},
              absent=["Strict-Transport-Security"] if t.quirks else [], body=css):
        t.expires("asset", r, 2592000)

    r = g(https, "example.com", "/favicon.ico", tls=True)
    if t.resp("favicon", r, 200, {"Strict-Transport-Security": "max-age=31536000"}):
        t.expires("favicon", r, 604800)

    r = g(https, "example.com", "/nope", tls=True)
    t.resp("missing page gets 404.html", r, 404, {"Strict-Transport-Security": "max-age=31536000"},
           body=env["files"]["srv/example.com/404.html"])

    r = g(https, "example.com", "/assets/app.css", headers={"Accept-Encoding": "gzip"}, tls=True)
    if t.resp("gzip css", r, 200, {"Content-Encoding": "gzip"}):
        t.eq("gzip css: body", r.text(), css)
    r = g(https, "example.com", "/logo.png", headers={"Accept-Encoding": "gzip"}, tls=True)
    t.resp("png is not compressed", r, 200, {"Content-Type": "image/png"}, absent=["Content-Encoding"])

    r = g(https, "example.com", "/index.html", headers={"Range": "bytes=0-4"}, tls=True)
    t.resp("range", r, 206, {"Content-Range": f"bytes 0-4/{len(index.encode())}"}, body=index[:5])

    r = g(https, "example.com", "/index.html", tls=True)
    if r is not None and r.header("etag"):
        r2 = g(https, "example.com", "/index.html", headers={"If-None-Match": r.header("etag")}, tls=True)
        t.resp("If-None-Match", r2, 304)
    else:
        t.check("index has an ETag", False)
    if r is not None and r.header("last-modified"):
        r2 = g(https, "example.com", "/index.html", headers={"If-Modified-Since": r.header("last-modified")}, tls=True)
        t.resp("If-Modified-Since", r2, 304)
    else:
        t.check("index has Last-Modified", False)

    r = g(https, "example.com", "/docs", tls=True)
    if t.resp("directory without slash redirects", r, 301):
        loc = r.header("location") or ""
        t.check("directory redirect: Location", loc in ("/docs/", f"https://example.com:{https}/docs/",
                                                       "https://example.com/docs/"), f"got {loc!r}")
    r = g(https, "example.com", "/docs/", tls=True)
    t.resp("directory index", r, 200, body=env["files"]["srv/example.com/docs/index.html"])

    t.eq("HTTP/2 offered", t.attempt("alpn", lambda: c.alpn(https, "example.com", ("h2", "http/1.1"))), "h2")
    t.eq("TLS 1.3", c.tls_version_ok(https, "example.com", ssl.TLSVersion.TLSv1_3), "TLSv1.3")
    t.eq("TLS 1.2", c.tls_version_ok(https, "example.com", ssl.TLSVersion.TLSv1_2), "TLSv1.2")


def suite_2(t, env, c):
    """Single-page app with a try_files fallback and an API under /api."""
    port = env["port80"]
    host = "app.example.com"
    g = lambda path, **k: t.attempt(path, lambda: c.request(port, host, path, **k))
    index = env["files"]["srv/app/dist/index.html"]

    t.resp("root", g("/"), 200, {"Content-Type": "text/html"}, body=index)
    t.resp("client route falls back to index.html", g("/users/42/edit"), 200, body=index)
    # A prefix location ending in "/" that proxies also answers its path without the slash, with a redirect.
    r = g("/api?x=1")
    if t.resp("/api redirects to /api/", r, 301):
        loc = r.header("location") or ""
        t.check("/api redirect: Location", loc in ("/api/?x=1", f"http://{host}:{port}/api/?x=1"), f"got {loc!r}")
    t.resp("existing file", g("/robots.txt"), 200, body=env["files"]["srv/app/dist/robots.txt"])

    r = g("/app.js")
    if t.resp("asset", r, 200, body=env["files"]["srv/app/dist/app.js"]):
        t.expires("asset", r, 31536000)
    t.resp("missing asset is 404, not index.html", g("/missing.js"), 404)
    t.resp("asset regex ignores case", g("/LOGO.SVG"), 200, body=env["files"]["srv/app/dist/LOGO.SVG"])

    r = g("/api/users?page=2", headers={"X-Forwarded-For": "203.0.113.9"})
    if t.resp("api", r, 200, {"X-Backend": "api"}):
        e = r.json()
        t.eq("api: path has /api/ replaced by /", e["path"], "/users?page=2")
        t.eq("api: Host", e["headers"].get("host"), host)
        t.eq("api: X-Real-IP", e["headers"].get("x-real-ip"), "127.0.0.1")
        t.eq("api: X-Forwarded-For", e["headers"].get("x-forwarded-for"), "203.0.113.9, 127.0.0.1")
        t.eq("api: X-Forwarded-Proto", e["headers"].get("x-forwarded-proto"), "http")
    r = g("/api/items", method="POST", body=b'{"name":"x"}', headers={"Content-Type": "application/json"})
    if t.resp("api POST", r, 200):
        e = r.json()
        t.eq("api POST: method", e["method"], "POST")
        t.eq("api POST: body", e["body"], '{"name":"x"}')
    # nginx checks regex locations before the /api/ prefix: an asset-looking API path is a static file.
    if t.quirks:
        t.resp("regex location beats /api/", g("/api/v1/bundle.js"), 404, absent=["X-Backend"])

    big = b"x" * (10 * 1024 * 1024 + 1)
    t.resp("body over 10m is refused", g("/api/upload", method="POST", body=big), 413)
    t.resp("body of 1m is accepted", g("/api/upload", method="POST", body=b"y" * (1024 * 1024)), 200)


def suite_3(t, env, c):
    """Reverse proxy with load balancing, health checks and WebSocket."""
    port = env["port80"]
    host = "lb.example.com"
    g = lambda path, **k: t.attempt(path, lambda: c.request(port, host, path, **k))

    t.resp("healthz", g("/healthz"), 200, {"Content-Type": "text/plain"}, body="ok")

    r = g("/hello?x=1", headers={"X-Forwarded-For": "198.51.100.7"})
    if t.resp("proxied", r, 200):
        e = r.json()
        t.eq("proxied: path", e["path"], "/hello?x=1")
        t.eq("proxied: Host", e["headers"].get("host"), host)
        t.eq("proxied: X-Forwarded-For", e["headers"].get("x-forwarded-for"), "198.51.100.7, 127.0.0.1")

    counts = {}
    for _ in range(30):
        r = g("/spread")
        if r is not None and r.status == 200:
            counts[r.header("x-backend")] = counts.get(r.header("x-backend"), 0) + 1
    t.check("balanced over the two primaries", counts.get("b1", 0) > 0 and counts.get("b2", 0) > 0, f"{counts}")
    t.check("weight 2 sends b1 more", counts.get("b1", 0) > counts.get("b2", 0), f"{counts}")
    t.check("backup idle while primaries are up", counts.get("b3", 0) == 0, f"{counts}")

    ws = t.attempt("websocket", lambda: websocket(port, host, "/socket", [b"hello", b"again"]))
    if ws is not None:
        t.eq("websocket: status", ws[0], 101)
        t.check("websocket: echo", len(ws[1]) == 2 and all(m.endswith(b":hello") or m.endswith(b":again")
                                                           for m in ws[1]), f"got {ws[1]!r}")

    env["backends"]["b1"].stop()
    statuses = {}
    names = {}
    for _ in range(10):
        r = g("/after-b1-down")
        if r is not None:
            statuses[r.status] = statuses.get(r.status, 0) + 1
            names[r.header("x-backend")] = names.get(r.header("x-backend"), 0) + 1
    t.check("b1 down: every request still answered", statuses == {200: 10}, f"{statuses}")
    t.check("b1 down: b2 serves", names.get("b2", 0) > 0 and names.get("b3", 0) == 0, f"{names}")

    env["backends"]["b2"].stop()
    r = g("/after-both-down")
    t.resp("primaries down: backup serves", r, 200, {"X-Backend": "b3"})


def websocket(port, host, path, messages):
    sock = socket.create_connection(("127.0.0.1", port), timeout=10)
    f = sock.makefile("rwb")
    key = base64.b64encode(os.urandom(16)).decode()
    f.write(
        (f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
         f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode()
    )
    f.flush()
    status = int(f.readline().split()[1])
    while f.readline() not in (b"\r\n", b""):
        pass
    got = []
    if status == 101:
        for m in messages:
            ws_write(f, 1, m, mask=True)
            frame = ws_read(f)
            got.append(frame[1] if frame else b"")
        ws_write(f, 8, b"", mask=True)
    sock.close()
    return status, got


def suite_4(t, env, c):
    """PHP site through PHP-FPM (FastCGI)."""
    port = env["port80"]
    host = "php.example.com"
    g = lambda path, **k: t.attempt(path, lambda: c.request(port, host, path, **k))

    r = g("/")
    if t.resp("index.php", r, 200, {"X-Script": "index.php"}):
        e = r.json()
        t.eq("index: SCRIPT_NAME", e["SCRIPT_NAME"], "/index.php")
        t.eq("index: REQUEST_URI", e["REQUEST_URI"], "/")
    r = g("/blog/2024/hello?tag=php&page=2")
    if t.resp("pretty URL goes to index.php", r, 200, {"X-Script": "index.php"}):
        e = r.json()
        t.eq("pretty URL: QUERY_STRING", e["QUERY_STRING"], "tag=php&page=2")
        t.eq("pretty URL: REQUEST_URI", e["REQUEST_URI"], "/blog/2024/hello?tag=php&page=2")
        t.eq("pretty URL: GET", e["GET"], {"tag": "php", "page": "2"})
    # "\.php$" does not match /info.php/extra/path, so try_files sends it to /index.php.
    r = g("/info.php/extra/path?q=1")
    if t.resp("path after a script falls back", r, 200, {"X-Script": "index.php"}):
        e = r.json()
        t.eq("path after a script: REQUEST_URI", e["REQUEST_URI"], "/info.php/extra/path?q=1")
        t.eq("path after a script: QUERY_STRING", e["QUERY_STRING"], "q=1")
    r = g("/info.php?q=1")
    if t.resp("script", r, 200, {"X-Script": "info.php"}):
        e = r.json()
        t.eq("script: SCRIPT_NAME", e["SCRIPT_NAME"], "/info.php")
        t.eq("script: SCRIPT_FILENAME", e["SCRIPT_FILENAME"], os.path.join(env["work"], "www/php/info.php"))
        t.eq("script: DOCUMENT_ROOT", e["DOCUMENT_ROOT"], os.path.join(env["work"], "www/php"))
    r = g("/info.php", method="POST", body=b"a=1&b=two", headers={"Content-Type": "application/x-www-form-urlencoded"})
    if t.resp("POST form", r, 200):
        e = r.json()
        t.eq("POST form: method", e["REQUEST_METHOD"], "POST")
        t.eq("POST form: fields", e["POST"], {"a": "1", "b": "two"})
        t.eq("POST form: HTTP_HOST", e["HTTP_HOST"], host)
    r = g("/status.php")
    t.resp("script status and headers", r, 201, {"X-Custom": "yes", "Content-Type": "text/plain;charset=UTF-8"},
           body="created")
    r = g("/go.php")
    t.resp("script redirect", r, 302, {"Location": "/elsewhere"})
    t.resp("subdirectory index.php", g("/admin/"), 200, {"X-Script": "admin/index.php"})
    # Content-Type is not compared: this config has no mime.types, so nginx sends its default_type,
    # text/plain, where Allium's built-in table says text/css.
    t.resp("static file", g("/style.css"), 200, body=env["files"]["www/php/style.css"])
    t.resp(".htaccess denied", g("/.htaccess"), 403)
    t.resp(".htpasswd denied", g("/sub/.htpasswd"), 403)
    r = g("/missing.php")
    t.resp("missing script", r, 404)


def suite_5(t, env, c):
    """TLS-terminating TCP stream proxy plus a rate-limited API."""
    api = env["port8080"]
    host = "api.example.com"

    def tls_stream():
        sock = socket.create_connection(("127.0.0.1", env["port6432"]), timeout=10)
        ctx = ssl.create_default_context(cafile=env["ca"])
        with ctx.wrap_socket(sock, server_hostname="db.example.com") as s:
            s.sendall(b"SELECT 1;")
            got = b""
            while len(got) < len(b"echo:SELECT 1;"):
                chunk = s.recv(1024)
                if not chunk:
                    break
                got += chunk
            return got

    t.eq("TLS stream", t.attempt("TLS stream", tls_stream), b"echo:SELECT 1;")

    def udp():
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(5)
        s.sendto(b"\x12\x34query", ("127.0.0.1", env["port53"]))
        data, _ = s.recvfrom(65536)
        s.close()
        return data

    t.eq("UDP stream", t.attempt("UDP stream", udp), b"udp:\x12\x34query")

    r = t.attempt("api", lambda: c.request(api, host, "/v1/things?id=3"))
    if t.resp("api", r, 200, {"X-Backend": "api"}):
        e = r.json()
        t.eq("api: path", e["path"], "/v1/things?id=3")
        t.eq("api: Host", e["headers"].get("host"), host)
    t.resp("outside /v1/ is 404", t.attempt("other", lambda: c.request(api, host, "/other")), 404)

    # The bucket: rate 10/s with burst 20 and nodelay answers 21 at once (the first plus 20 of burst), then 503.
    time.sleep(2.5)  # let the requests above drain from the bucket
    statuses = []
    start = time.time()
    for _ in range(40):
        r = t.attempt("burst", lambda: c.request(api, host, "/v1/burst"))
        statuses.append(r.status if r else 0)
    took = time.time() - start
    ok = statuses.count(200)
    allowed = 21 + int(took * 10) + 1
    t.check("burst: 21 pass at once", 21 <= ok <= allowed, f"{ok} passed in {took:.2f}s: {statuses}")
    t.check("burst: the rest get 503", ok + statuses.count(503) == 40, f"{statuses}")
    t.check("burst: first 21 pass", statuses[:21] == [200] * 21, f"{statuses}")


SUITES = {1: suite_1, 2: suite_2, 3: suite_3, 4: suite_4, 5: suite_5}


# ---------------------------------------------------------------- scratch layout and config rewriting


PHP_INDEX = r"""<?php
header('Content-Type: application/json');
header('X-Script: ' . ltrim(substr($_SERVER['SCRIPT_FILENAME'], strlen($_SERVER['DOCUMENT_ROOT'])), '/'));
$keys = ['SCRIPT_NAME', 'SCRIPT_FILENAME', 'PATH_INFO', 'QUERY_STRING', 'REQUEST_URI', 'REQUEST_METHOD',
         'HTTP_HOST', 'DOCUMENT_ROOT'];
$out = [];
foreach ($keys as $k) { $out[$k] = $_SERVER[$k] ?? null; }
$out['GET'] = (object)$_GET;
$out['POST'] = (object)$_POST;
echo json_encode($out);
"""

FILES = {
    "srv/example.com/index.html": "<!doctype html><title>Example</title><h1>Example home</h1>\n",
    "srv/example.com/404.html": "<!doctype html><title>Not found</title><p>No such page.</p>\n",
    # Larger than Allium's own compression threshold (512 bytes), so the examples compress it too.
    "srv/example.com/assets/app.css": "body { margin: 0; font-family: system-ui, sans-serif; color: #222; }\n" * 12,
    "srv/example.com/favicon.ico": "ICO",
    "srv/example.com/docs/index.html": "<h1>Docs</h1>\n",
    "srv/app/dist/index.html": "<!doctype html><div id=app></div><script src=/app.js></script>\n",
    "srv/app/dist/app.js": "console.log('app');\n",
    "srv/app/dist/LOGO.SVG": "<svg xmlns='http://www.w3.org/2000/svg'/>\n",
    "srv/app/dist/robots.txt": "User-agent: *\n",
    "www/php/index.php": PHP_INDEX,
    "www/php/info.php": PHP_INDEX,
    "www/php/admin/index.php": PHP_INDEX,
    "www/php/status.php": "<?php\nhttp_response_code(201);\nheader('X-Custom: yes');\nheader('Content-Type: text/plain;charset=UTF-8');\necho 'created';\n",
    "www/php/go.php": "<?php\nheader('Location: /elsewhere');\n",
    "www/php/style.css": "p { color: red }\n",
    "www/php/.htaccess": "Deny from all\n",
    "www/php/sub/.htpasswd": "user:secret\n",
}

PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")


def make_layout(work):
    for rel, text in FILES.items():
        p = os.path.join(work, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)
    with open(os.path.join(work, "srv/example.com/logo.png"), "wb") as f:
        f.write(PNG * 20)
    for d in ("ssl", "logs", "run", "nginx/logs"):
        os.makedirs(os.path.join(work, d), exist_ok=True)
    ssl_dir = os.path.join(work, "ssl")
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
         "-keyout", f"{ssl_dir}/ca.key", "-out", f"{ssl_dir}/ca.pem", "-days", "2", "-subj", "/CN=acceptance-ca",
         "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign"],
        check=True, capture_output=True)
    for name, sans in (("example.com", "DNS:example.com,DNS:www.example.com"), ("db", "DNS:db.example.com")):
        subprocess.run(
            ["openssl", "req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
             "-keyout", f"{ssl_dir}/{name}.key", "-out", f"{ssl_dir}/{name}.csr", "-subj", f"/CN={name}"],
            check=True, capture_output=True)
        with open(f"{ssl_dir}/{name}.ext", "w") as f:
            f.write(f"subjectAltName={sans}\nbasicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                    "extendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\n")
        subprocess.run(
            ["openssl", "x509", "-req", "-in", f"{ssl_dir}/{name}.csr", "-CA", f"{ssl_dir}/ca.pem", "-CAkey",
             f"{ssl_dir}/ca.key", "-CAcreateserial", "-out", f"{ssl_dir}/{name}.pem", "-days", "2", "-extfile",
             f"{ssl_dir}/{name}.ext"], check=True, capture_output=True)
    # nginx's workers may run as an unprivileged user: let them read the tree.
    for d, _, files in os.walk(work):
        os.chmod(d, 0o755)
        for f in files:
            os.chmod(os.path.join(d, f), 0o644)
    os.chmod(work, 0o755)


NGINX = shutil.which("nginx") or "/usr/sbin/nginx"


def nginx_conf_dir():
    v = subprocess.run([NGINX, "-V"], capture_output=True, text=True).stderr
    for part in v.split():
        if part.startswith("--conf-path="):
            d = os.path.dirname(part.split("=", 1)[1])
            if os.path.exists(os.path.join(d, "mime.types")):
                return d
    for d in ("/etc/nginx", "/usr/local/etc/nginx", "/opt/homebrew/etc/nginx", "/usr/local/nginx/conf"):
        if os.path.exists(os.path.join(d, "mime.types")):
            return d
    return None


def render(n, work, env):
    """The reference config with its ports, paths and upstreams pointed at the scratch layout."""
    with open(os.path.join(HERE, CONFIGS[n])) as f:
        text = f.read()
    w = work
    subs = [
        ("user nginx;\n", ""),
        ("/var/log/nginx/error.log", f"{w}/logs/error.log"),
        ("/run/nginx.pid", f"{w}/run/nginx.pid"),
        ("/etc/ssl/example.com", f"{w}/ssl/example.com"),
        ("/etc/ssl/db", f"{w}/ssl/db"),
        ("/srv/", f"{w}/srv/"),
        ("/var/www/php", f"{w}/www/php"),
        ("unix:/run/php/php8.3-fpm.sock", f"unix:{w}/run/php-fpm.sock"),
        ("127.0.0.1:3000", f"127.0.0.1:{env['backends']['api'].port if 'api' in env['backends'] else 0}"),
        ("127.0.0.1:9000", f"127.0.0.1:{env['backends']['api'].port if 'api' in env['backends'] else 0}"),
    ]
    for i, b in ((11, "b1"), (12, "b2"), (13, "b3")):
        if b in env["backends"]:
            subs.append((f"10.0.0.{i}:8080", f"127.0.0.1:{env['backends'][b].port}"))
    if "tcp" in env:
        subs.append(("10.0.1.5:5432", f"127.0.0.1:{env['tcp'].port}"))
    if "udp" in env:
        subs.append(("10.0.1.53:53", f"127.0.0.1:{env['udp'].port}"))
    if not has_ipv6():
        subs.append(("listen [::]:80;\n", ""))
    subs += [
        ("listen 80;", f"listen 127.0.0.1:{env['port80']};"),
        ("listen [::]:80;", f"listen [::1]:{env['port80']};"),
        ("listen 443 ssl;", f"listen 127.0.0.1:{env['port443']} ssl;"),
        ("listen 8080;", f"listen 127.0.0.1:{env['port8080']};"),
        ("listen 6432 ssl;", f"listen 127.0.0.1:{env['port6432']} ssl;"),
        ("listen 53 udp;", f"listen 127.0.0.1:{env['port53']} udp;"),
    ]
    for old, new in subs:
        text = text.replace(old, new)
    path = os.path.join(work, f"nginx-{n}.conf")
    with open(path, "w") as f:
        f.write(text)
    # The relative includes (mime.types, fastcgi_params) resolve beside the config, as in /etc/nginx.
    src = nginx_conf_dir()
    for inc in ("mime.types", "fastcgi_params"):
        dst = os.path.join(work, inc)
        if not os.path.exists(dst):
            if src:
                shutil.copy(os.path.join(src, inc), dst)
            else:
                with open(dst, "w") as f:
                    f.write("# placeholder\n")
    return path


EXAMPLES = {n: os.path.join(ROOT, "examples", name) for n, name in CONFIGS.items()}


def privileged_ports_free():
    if os.geteuid() != 0:
        return False
    for p in (80, 443):
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(("127.0.0.1", p))
        except OSError:
            return False
        finally:
            s.close()
    return True


def render_example(n, work, env):
    """The hand-written example with its paths, backends and ports pointed at the scratch layout."""
    with open(EXAMPLES[n]) as f:
        text = f.read()
    w = work
    api = env["backends"]["api"].port if "api" in env["backends"] else 0
    subs = [
        ("/etc/ssl/db", f"{w}/ssl/db"),
        ("/srv/", f"{w}/srv/"),
        ("/var/www/php", f"{w}/www/php"),
        ("unix:/run/php/php8.3-fpm.sock", f"unix:{w}/run/php-fpm.sock"),
        ("127.0.0.1:3000", f"127.0.0.1:{api}"),
        ("127.0.0.1:9000", f"127.0.0.1:{api}"),
        ("http://app.example.com\n", f"http://app.example.com:{env['port80']}\n"),
        ("http://lb.example.com\n", f"http://lb.example.com:{env['port80']}\n"),
        ("http://php.example.com\n", f"http://php.example.com:{env['port80']}\n"),
        ("http://api.example.com:8080", f"http://api.example.com:{env['port8080']}"),
        ("stream :6432", f"stream :{env['port6432']}"),
        ("stream :53", f"stream :{env['port53']}"),
        # Config 1 uses automatic HTTPS on ports 80 and 443; the test brings its own certificate.
        ("example.com, www.example.com\n",
         f"example.com, www.example.com\n    tls {w}/ssl/example.com.pem {w}/ssl/example.com.key\n"),
    ]
    for i, b in ((11, "b1"), (12, "b2"), (13, "b3")):
        if b in env["backends"]:
            subs.append((f"10.0.0.{i}:8080", f"127.0.0.1:{env['backends'][b].port}"))
    if "tcp" in env:
        subs.append(("10.0.1.5:5432", f"127.0.0.1:{env['tcp'].port}"))
    if "udp" in env:
        subs.append(("10.0.1.53:53", f"127.0.0.1:{env['udp'].port}"))
    for old, new in subs:
        text = text.replace(old, new)
    text = f"global\n    bind 127.0.0.1\n    storage {w}/data\n\n" + text
    path = os.path.join(work, f"example-{n}.conf")
    with open(path, "w") as f:
        f.write(text)
    return path


def wait_port(port, timeout=20.0, udp=False):
    end = time.time() + timeout
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.5):
                return True
        except OSError:
            time.sleep(0.1)
    return False


def start_php_fpm(work):
    fpm = shutil.which("php-fpm") or next(
        (shutil.which(f"php-fpm{v}") for v in ("8.4", "8.3", "8.2", "8.1") if shutil.which(f"php-fpm{v}")), None)
    if not fpm:
        for p in ("/usr/sbin/php-fpm8.3", "/usr/sbin/php-fpm8.2", "/usr/sbin/php-fpm"):
            if os.path.exists(p):
                fpm = p
    if not fpm:
        return None
    conf = os.path.join(work, "php-fpm.conf")
    user = "" if os.geteuid() != 0 else "user = nobody\ngroup = nogroup\n"
    with open(conf, "w") as f:
        f.write(
            f"[global]\npid = {work}/run/php-fpm.pid\nerror_log = {work}/logs/php-fpm.log\ndaemonize = no\n"
            f"[www]\n{user}listen = {work}/run/php-fpm.sock\nlisten.mode = 0666\n"
            "pm = static\npm.max_children = 4\nclear_env = no\n")
    args = [fpm, "-y", conf, "-n"]
    if os.geteuid() == 0:
        args.append("-R")
    p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=open(f"{work}/logs/php-fpm.out", "w"))
    end = time.time() + 10
    while time.time() < end and not os.path.exists(f"{work}/run/php-fpm.sock"):
        time.sleep(0.1)
    return p


def start_server(kind, n, conf, work, allium, failures):
    """Starts nginx or Allium on the rendered config; returns the process, or None after recording why not."""
    log = open(os.path.join(work, "logs", f"{kind}-{n}.out"), "w")
    if kind == "nginx":
        nginx = NGINX
        g = "daemon off;" + (" user root;" if os.geteuid() == 0 and "user " not in open(conf).read() else "")
        args = [nginx, "-p", os.path.join(work, "nginx") + "/", "-c", conf, "-g", g]
        test = subprocess.run(args + ["-t"], capture_output=True, text=True)
        if test.returncode != 0:
            failures.append(f"nginx config {n}: nginx -t failed: {test.stderr.strip()}")
            return None
    elif kind == "example":
        args = [allium, "run", conf]
    else:
        # The reference file itself must convert with nothing left over (exit 0), before the copy is served.
        ref = subprocess.run([allium, "import", os.path.join(HERE, CONFIGS[n]), "-o", os.devnull],
                             capture_output=True, text=True)
        if ref.returncode != 0:
            failures.append(f"allium config {n}: allium import {CONFIGS[n]} exit {ref.returncode}: "
                            f"{ref.stderr.strip()}")
        out = os.path.join(work, f"allium-{n}.conf")
        imp = subprocess.run([allium, "import", conf, "-o", out], capture_output=True, text=True)
        if imp.returncode != 0:
            failures.append(f"allium config {n}: allium import exit {imp.returncode}: {imp.stderr.strip()}")
            if imp.returncode != 4:
                return None
        args = [allium, "run", out]
    return subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)


def stop(p):
    if p is None:
        return
    try:
        os.killpg(p.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        p.wait(5)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.wait()


def run_config(kind, n, allium, keep):
    work = tempfile.mkdtemp(prefix=f"allium-accept-{kind}-{n}-")
    failures = []
    t = Run(kind, n)
    procs = []
    env = {"work": work, "files": FILES, "backends": {}, "ca": os.path.join(work, "ssl", "ca.pem")}
    try:
        make_layout(work)
        for p in ("port80", "port443", "port8080", "port6432", "port53"):
            env[p] = free_port()
        if kind == "example" and n == 1:
            if not privileged_ports_free():
                print(f"example config 1: skipped (automatic HTTPS needs ports 80 and 443: run as root)",
                      file=sys.stderr)
                return failures, 0
            env["port80"], env["port443"] = 80, 443
        if n in (2, 5):
            env["backends"]["api"] = Backend("api")
        if n == 3:
            for b in ("b1", "b2", "b3"):
                env["backends"][b] = Backend(b)
        if n == 5:
            env["tcp"] = TcpEcho()
            env["udp"] = UdpEcho()
        if n == 4:
            fpm = start_php_fpm(work)
            if fpm is None:
                failures.append(f"{kind} config 4: php-fpm not found")
                return failures, 0
            procs.append(fpm)
        conf = render_example(n, work, env) if kind == "example" else render(n, work, env)
        server = start_server(kind, n, conf, work, allium, failures)
        if server is None:
            return failures, 0
        procs.append(server)
        port = {1: "port443", 5: "port8080"}.get(n, "port80")
        if not wait_port(env[port]):
            log = open(os.path.join(work, "logs", f"{kind}-{n}.out")).read()
            failures.append(f"{kind} config {n}: server did not start: {log.strip()[-800:]}")
            return failures, 0
        if n == 1:
            wait_port(env["port80"])
        if n == 5:
            # The stream listeners may open after the HTTP port; UDP can't be probed, so give it a moment too.
            wait_port(env["port6432"])
            time.sleep(0.5)
        SUITES[n](t, env, Client(env["ca"]))
        failures += t.failures
        return failures, t.checks
    finally:
        for p in reversed(procs):
            stop(p)
        for b in env["backends"].values():
            try:
                b.stop()
            except Exception:
                pass
        for k in ("tcp", "udp"):
            if k in env:
                env[k].stop()
        if keep or failures:
            print(f"{kind} config {n}: files kept in {work}", file=sys.stderr)
        else:
            shutil.rmtree(work, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", choices=["nginx", "allium", "example"], required=True)
    ap.add_argument("--allium", default=os.path.join(ROOT, ".build", "allium"))
    ap.add_argument("--nginx", help="the nginx to test (1.25.1 or later, with the stream and ssl modules)")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("configs", nargs="*", type=int)
    a = ap.parse_args()
    global NGINX
    if a.nginx:
        NGINX = a.nginx
    total_failures = []
    checks = 0
    for n in a.configs or sorted(CONFIGS):
        f, k = run_config(a.server, n, a.allium, a.keep)
        for line in f:
            print(line)
        total_failures += f
        checks += k
    print(f"acceptance ({a.server}): {checks} checks, {len(total_failures)} failed")
    sys.exit(1 if total_failures else 0)


if __name__ == "__main__":
    main()
