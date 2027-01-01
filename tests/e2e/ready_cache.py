"""The short path (server/ready.ail) for cache hits.

Usage: ready_cache.py CONF_DIR ALLIUM BACKEND_PORT SITE_PORT ADMIN_PORT

Runs a backend whose every reply is different, and Allium in front of it with
`cache` (a `ttl` of 3 s), and asks for the same few targets over kept and closed
connections: every hit must be the reply the backend gave last for that host and
target, with the right `age` and a current date, until it expires or is purged.
Prints `same` or what was wrong.
"""

import email.utils
import http.client
import http.server
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.request

DIR, ALLIUM = sys.argv[1:3]
BACK, SITE, ADMIN = map(int, sys.argv[3:6])
CONF = f"""global
    bind 127.0.0.1
    admin 127.0.0.1:{ADMIN}
    log {DIR}/cache.log format json
:{SITE}
    http2 on
    cache
        ttl 3s
    proxy -> 127.0.0.1:{BACK}
"""
asked = {}


class Backend(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        key = (self.headers["host"], self.path)
        asked[key] = asked.get(key, 0) + 1
        body = json.dumps([*key, asked[key], self.headers.get("x-v", "")]).encode()
        self.send_response(200)
        if self.path == "/vary":
            self.send_header("vary", "x-v")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


class Wrong(Exception):
    pass


def get(c, host, path, **headers):
    c.request("GET", path, headers={"host": host, **{k.replace("_", "-"): v for k, v in headers.items()}})
    r = c.getresponse()
    body = r.read()
    if abs(email.utils.parsedate_to_datetime(r.headers["date"]).timestamp() - time.time()) > 2:
        raise Wrong(f"an old date: {r.headers['date']}")
    return r, body


def ready():
    text = urllib.request.build_opener(urllib.request.ProxyHandler({})).open(f"http://127.0.0.1:{ADMIN}/metrics").read()
    return int(re.search(rb"^allium_ready_replies_total (\d+)$", text, re.M)[1])


def hits(c, host, path, want, stored, n, **headers):
    """Asks `n` times: each a hit of `want`, stored between the two times `stored`."""
    for _ in range(n):
        t0 = time.time()
        r, body = get(c, host, path, **headers)
        t1 = time.time()
        if json.loads(body) != want or r.headers["cache-status"] != "allium; hit":
            raise Wrong(f"{host} {path}: {body!r} {r.headers['cache-status']}, want {want}")
        age = int(r.headers["age"])
        if not int(t0 - stored[1]) <= age <= int(t1 - stored[0]) + 1:
            raise Wrong(f"{host} {path}: age {age} after {t0 - stored[1]:.2f} s")


def fetch(c, host, path, n, **headers):
    """The `n`th fetch from the backend; when it was stored."""
    t0 = time.time()
    r, body = get(c, host, path, **headers)
    if json.loads(body)[:3] != [host, path, n] or "stored" not in r.headers["cache-status"]:
        raise Wrong(f"{host} {path}: {body!r} {r.headers['cache-status']}, want fetch {n}")
    return json.loads(body), (t0, time.time())


def main():
    c = http.client.HTTPConnection("127.0.0.1", SITE, timeout=5)
    before = ready()
    kept = {}
    for host, path in [("a", "/x"), ("b", "/x"), ("a", "/x?q=1"), ("a", "/X")]:
        kept[host, path] = fetch(c, host, path, 1)
    start = time.time()
    while time.time() - start < 2.2:
        for (host, path), (want, stored) in kept.items():
            hits(c, host, path, want, stored, 5)
            hits(http.client.HTTPConnection("127.0.0.1", SITE, timeout=5), host, path, want, stored, 1, connection="close")
    if ready() - before < 100:
        return f"the short path answered only {ready() - before}"
    # Expired: fetched again, though it was answered by the short path until now.
    while time.time() - start < 3.2:
        get(c, "b", "/x")
    fetch(c, "a", "/x", 2)
    # A purge is seen by the very next request.
    n = 2
    for _ in range(5):
        want, stored = fetch(c, "a", "/p", n - 1)
        hits(c, "a", "/p", want, stored, 20)
        req = urllib.request.Request(f"http://127.0.0.1:{ADMIN}/cache/purge", data=b'{"prefix":""}', method="POST")
        urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req).read()
        n += 1
    # A reply that varies is matched on every request.
    for v in ("1", "2"):
        for _ in range(4):
            _, body = get(c, "a", "/vary", x_v=v)
            if json.loads(body)[3] != v:
                return f"the reply for another x-v: {body!r}"
    # A request that asks for less than a plain GET takes the full path.
    fetch(c, "a", "/r", 1)
    for _ in range(3):
        get(c, "a", "/r")
    used = ready()
    get(c, "a", "/r", range="bytes=0-1")
    if ready() != used:
        return "a range request took the short path"
    # Over HTTP/2, where this curl has it: many hits on one connection, then a purge.
    url = f"http://127.0.0.1:{SITE}/h2"
    curl = ["curl", "-s", "-i", "--noproxy", "*", "--http2-prior-knowledge"]
    if b"HTTP2" in subprocess.run(["curl", "-V"], capture_output=True).stdout:
        for fetched in (1, 2):
            used = ready()
            out = subprocess.run(curl + [url] * 40, capture_output=True).stdout.decode()
            bodies = re.findall(r"^\[.*?\]", out, re.M)
            if len(bodies) != 40 or any(json.loads(b)[1:3] != ["/h2", fetched] for b in bodies):
                return f"over HTTP/2, fetch {fetched}: {out[:300]!r}"
            if out.count("cache-status: allium; hit") != 39 or ready() - used < 30:
                return f"over HTTP/2: {ready() - used} by the short path"
            urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req).read()
    time.sleep(0.3)
    lines = [json.loads(x) for x in open(f"{DIR}/cache.log")]
    if len({json.dumps(sorted(x)) for x in lines if x["uri"] == "/x"}) > 2:
        return "log lines with different fields"
    return "same"


server = http.server.ThreadingHTTPServer(("127.0.0.1", BACK), Backend)
threading.Thread(target=server.serve_forever, daemon=True).start()
with open(f"{DIR}/cache.conf", "w") as f:
    f.write(CONF)
p = subprocess.Popen([ALLIUM, "run", f"{DIR}/cache.conf"], stderr=subprocess.DEVNULL)
try:
    for _ in range(100):
        try:
            ready()
            break
        except OSError:
            time.sleep(0.05)
    print(main())
except Wrong as e:
    print(e)
finally:
    p.terminate()
    p.wait(10)
