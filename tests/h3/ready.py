"""The short path for static files (server/ready.ail) over HTTP/3 against the full one.

Usage: ready.py SHORT_PORT FULL_PORT METRICS_PORT CA WWW LOG_SHORT LOG_FULL

Two sites serve the same directory. The second also has `compress off`, which
changes no reply but sends the site down the full path. Every request goes to both,
after two that leave a reply ready: status, headers, body and access log must be the
same. Then a replaced file must be seen within a second. Prints `same` or what
differed.
"""

import asyncio
import email.utils
import json
import os
import re
import sys
import time
import urllib.request
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.connection import QuicConnection

SHORT, FULL, METRICS = map(int, sys.argv[1:4])
CA, WWW, LOGS = sys.argv[4], sys.argv[5], sys.argv[6:8]

PATHS = ["/", "/a.bin", "/x.json", "/sub/", "/sub", "/none", "/sp%20ace.txt", "/a.bin?q=1", "/%61.bin", "/empty.txt", "/large.bin"]
HEADERS = [
    [], [("range", "bytes=0-9")], [("if-none-match", "*")], [("accept-encoding", "gzip, br")],
    [("content-length", "0")], [("x-a", "b"), ("user-agent", "t")],
]


class Client(QuicConnectionProtocol):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.h3 = H3Connection(self._quic)
        self.waiting = {}

    def quic_event_received(self, event):
        for e in self.h3.handle_event(event):
            got = self.waiting.get(e.stream_id)
            if got is None:
                continue
            if isinstance(e, HeadersReceived):
                got["headers"] += e.headers
            elif isinstance(e, DataReceived):
                got["body"] += e.data
            if e.stream_ended:
                self.waiting.pop(e.stream_id)["done"].set_result(None)

    async def ask(self, method, path, extra):
        sid = self._quic.get_next_available_stream_id()
        got = {"headers": [], "body": b"", "done": asyncio.get_running_loop().create_future()}
        self.waiting[sid] = got
        fields = [(":method", method), (":scheme", "https"), (":authority", "localhost"), (":path", path)] + extra
        self.h3.send_headers(sid, [(k.encode(), v.encode()) for k, v in fields], end_stream=True)
        self.transmit()
        await asyncio.wait_for(got["done"], 10)
        # A kept reply is sent with the date of now.
        dates = [v for k, v in got["headers"] if k == b"date"]
        if len(dates) != 1 or abs(email.utils.parsedate_to_datetime(dates[0].decode()).timestamp() - time.time()) > 3:
            return ("bad date", got["headers"])
        return ([(k, v) for k, v in got["headers"] if k != b"date"], got["body"])


async def connect(port):
    cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="localhost")
    cfg.load_verify_locations(CA)
    addr = ("127.0.0.1", port)
    _, c = await asyncio.get_running_loop().create_datagram_endpoint(
        lambda: Client(QuicConnection(configuration=cfg)), remote_addr=addr)
    c.connect(addr)
    await c.wait_connected()
    return c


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
    return sorted(out)


async def main():
    short, full = await connect(SHORT), await connect(FULL)
    try:
        return await compare(short, full)
    finally:
        for c in (short, full):
            c.close()
        await asyncio.sleep(0.1)


async def compare(short, full):
    cases = [(m, p, h) for m in ("GET", "HEAD", "POST") for p in PATHS for h in HEADERS]
    for m, p, h in cases:
        for ask in [("GET", p, []), ("GET", p, []), (m, p, h)]:
            a, b = await short.ask(*ask), await full.ask(*ask)
            if a != b:
                return f"different for {ask}: {str(a)[:300]} and {str(b)[:300]}"
    if ready_count() < len(cases):
        return f"the short path answered only {ready_count()}"
    # Many at once on one connection.
    many = await asyncio.gather(*[short.ask("GET", "/a.bin", []) for _ in range(90)])
    await asyncio.gather(*[full.ask("GET", "/a.bin", []) for _ in range(90)])
    if any(r != many[0] for r in many) or many[0][1] != open(os.path.join(WWW, "a.bin"), "rb").read():
        return "different replies to requests at once"
    a = b = []
    for _ in range(50):
        await asyncio.sleep(0.1)
        old, a, b = len(a), log_lines(LOGS[0]), log_lines(LOGS[1])
        if len(a) == len(b) == old:
            break
    if a != b:
        return f"different logs, {len(a)} and {len(b)} lines: {sorted(set(a) ^ set(b))[:2]}"
    # The kept reply gets the date of each new second.
    for _ in range(3):
        await asyncio.sleep(0.5)
        if (await short.ask("GET", "/a.bin", []))[0] == "bad date":
            return "an old date"
    # A replaced file is seen within `valid` (1 s).
    await short.ask("GET", "/x.json", [])
    with open(os.path.join(WWW, "new"), "w") as f:
        f.write("[1, 2, 3]")
    os.replace(os.path.join(WWW, "new"), os.path.join(WWW, "x.json"))
    end = time.time() + 1.3
    while (await short.ask("GET", "/x.json", []))[1] != b"[1, 2, 3]":
        if time.time() > end:
            return "a replaced file is still sent old after 1.3 s"
        await asyncio.sleep(0.05)
    return "same"


print(asyncio.run(main()))
