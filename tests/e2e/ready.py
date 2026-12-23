"""The short path for small static files (server/ready.ail) against the full one.

Usage: ready.py SHORT_PORT FULL_PORT METRICS_PORT WWW LOG_SHORT LOG_FULL

Two sites serve the same directory. The second also has `compress off`,
which changes no reply but sends the site down the full path. Every request
goes to both, over one connection each, after two requests that leave a
reply ready; status line, headers, body and access log must be the same.
Prints one line, `same N` or what differed.
"""

import email.utils
import json
import os
import random
import re
import socket
import sys
import time
import urllib.request

SHORT, FULL, METRICS = map(int, sys.argv[1:4])
WWW, LOGS = sys.argv[4], sys.argv[5:7]

PATHS = [
    "/", "/index.html", "/a.bin", "/x.json", "/sub/", "/sub", "/.hidden", "/none",
    "/sp%20ace.txt", "/a.bin?q=1", "/%61.bin", "//a.bin", "/sub/../a.bin", "/large.bin", "/empty.txt",
]
HEADERS = [
    "", "range: bytes=0-9\r\n", "if-none-match: *\r\n", 'if-none-match: "zz"\r\n',
    "if-modified-since: Tue, 22 Dec 2037 10:00:00 GMT\r\n",
    "if-unmodified-since: Tue, 22 Dec 2009 10:00:00 GMT\r\n", 'if-match: "q"\r\n',
    'range: bytes=0-9\r\nif-range: "q"\r\n', "accept-encoding: gzip, br\r\n",
    "accept: application/json\r\n", "connection: close\r\n", "connection: keep-alive\r\n",
    "connection: upgrade\r\nupgrade: h2c\r\n", "content-length: 0\r\n", "expect: 100-continue\r\n",
]


def read_reply(s, req):
    """The next reply: its head without the date, and its body."""
    data = b""
    while b"\r\n\r\n" not in data:
        got = s.recv(65536)
        if not got:
            return ("closed", data)
        data += got
    head, _, body = data.partition(b"\r\n\r\n")
    size = re.search(rb"content-length: (\d+)", head)
    want = int(size[1]) if size and not req.startswith(b"HEAD") and b" 304 " not in head[:14] else 0
    while len(body) < want:
        got = s.recv(65536)
        if not got:
            break
        body += got
    dates = re.findall(rb"\r\ndate: \w{3}, \d\d \w{3} \d{4} \d\d:\d\d:\d\d GMT", head)
    if len(dates) != 1:
        return ("dates", head)
    # A kept reply is sent with the date of now, not of when it was made.
    if abs(email.utils.parsedate_to_datetime(dates[0][8:].decode()).timestamp() - time.time()) > 3:
        return ("old date", head)
    return (head.replace(dates[0], b"").replace(b":%d" % s.getpeername()[1], b":PORT"), body)


def ask(port, requests):
    out = []
    with socket.create_connection(("127.0.0.1", port)) as s:
        s.settimeout(5)
        for r in requests:
            try:
                s.sendall(r)
                out.append(read_reply(s, r))
            except (BrokenPipeError, ConnectionResetError):
                # The server had closed: whether that reads as an end or a
                # reset is down to timing (macOS reports the reset).
                out.append(("closed", b""))
                break
            except OSError as e:
                out.append(("error", type(e).__name__))
                break
            if out[-1][0] == "closed":
                break
    return out


def plain(path):
    return f"GET {path} HTTP/1.1\r\nhost: x\r\n\r\n".encode()


def ready_count():
    text = urllib.request.build_opener(urllib.request.ProxyHandler({})).open(
        f"http://127.0.0.1:{METRICS}/metrics").read().decode()
    return int(re.search(r"^allium_ready_replies_total (\d+)$", text, re.M)[1])


def log_lines(path):
    """The access log, without what differs between any two requests."""
    out = []
    for line in open(path):
        e = json.loads(line)
        for k in [k for k in e if re.search("time|ts|duration|ms|port|client|remote|peer|id|host|site", k)]:
            del e[k]
        out.append(json.dumps(e, sort_keys=True).replace(f":{SHORT}", "").replace(f":{FULL}", ""))
    return out


def main():
    cases = [
        f"{m} {p} HTTP/{v}\r\nhost: x\r\n{h}\r\n".encode()
        for m in ("GET", "HEAD", "POST") for p in PATHS for h in HEADERS for v in ("1.1", "1.0")
    ]
    random.Random(1).shuffle(cases)
    before = ready_count()
    replies = 0
    for c in cases:
        p = plain(c.split(b" ")[1].decode())
        short = ask(SHORT, [p, p, c, p])
        used = ready_count() if replies == 0 else None
        full = ask(FULL, [p, p, c, p])
        if used is not None and ready_count() != used:
            return "the full path's site used the short path"
        if short != full:
            return f"different for {c!r}: {short} and {full}"
        replies += len(short)
    # A reply that closes the connection is kept apart from one that does not.
    closing = "GET {} HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n"
    for p in PATHS:
        for r in [plain(p), closing.format(p).encode(), closing.format(p).encode(), plain(p)]:
            short = ask(SHORT, [r, r])
            if short != ask(FULL, [r, r]):
                return f"different for {r!r}: {short}"
    # Each thread keeps its own replies, so a thread's first closing request takes the full path.
    r = closing.format("/a.bin").encode()
    used = ready_count()
    short = [ask(SHORT, [r]) for _ in range(100)]
    closed_ready = ready_count() - used
    if short != [ask(FULL, [r]) for _ in range(100)]:
        return "different for closing requests in a row"
    if closed_ready < 50:
        return f"of 100 closing requests only {closed_ready} used the short path"
    if ready_count() - before < len(cases):
        return f"the short path answered only {ready_count() - before}"
    # The log is written by its own task, so it may come a little later.
    a = b = []
    for _ in range(50):
        time.sleep(0.1)
        old, a, b = len(a), log_lines(LOGS[0]), log_lines(LOGS[1])
        if len(a) == len(b) == old:
            break
    if len(a) != len(b):
        return f"{len(a)} log lines and {len(b)}"
    # Each connection is its own task, so lines of two connections may be written
    # in either order.
    for x, y in zip(sorted(a), sorted(b)):
        if x != y:
            return f"different log lines: {x} and {y}"
    # A file too large to keep whole takes the short path too: its head is kept.
    used = ready_count()
    ask(SHORT, [plain("/large.bin")] * 3)
    if ready_count() - used < 2:
        return "a large file did not use the short path"
    # It is looked up every time, so a new version is sent at once.
    fresh = os.urandom(90000)
    with open(os.path.join(WWW, "new"), "wb") as f:
        f.write(fresh)
    os.replace(os.path.join(WWW, "new"), os.path.join(WWW, "large.bin"))
    if ask(SHORT, [plain("/large.bin")])[0][1] != fresh:
        return "a replaced large file was sent old"
    # A replaced file is seen within `valid` (1 s).
    ask(SHORT, [plain("/x.json")])
    with open(os.path.join(WWW, "new"), "w") as f:
        f.write("[1, 2, 3]")
    os.replace(os.path.join(WWW, "new"), os.path.join(WWW, "x.json"))
    deadline = time.time() + 1.3
    while ask(SHORT, [plain("/x.json")])[0][1] != b"[1, 2, 3]":
        if time.time() > deadline:
            return "a replaced file is still sent old after 1.3 s"
        time.sleep(0.05)
    return f"same {replies}"


print(main())
