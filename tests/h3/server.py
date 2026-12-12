"""An HTTP/3 server for tests/h3/upstream.sh, on aioquic: a backend that
Allium proxies to over HTTP/3 (`h3://` targets).

Usage: server.py PORT CERT KEY [--retry]
  --retry  answer every new connection's first Initial with a Retry

Every reply has `x-backend: aioquic` and `x-conn: N`, where N counts the
QUIC connections the server has accepted, so a test can see a connection
reused. The paths:
  /echo        200, the body `METHOD PATH BODY-LENGTH authority=AUTHORITY`
  /big?n=N     200, N bytes of `a`, in DATA frames of 16 KiB
  /trailers    200, `body`, then trailers `grpc-status: 0`, `x-sum: 42`
  /status/N    status N, no body
  /slow        200 after 3 seconds
  anything else 404"""
import asyncio, sys
from aioquic.asyncio import serve
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import HandshakeCompleted

connections = 0


class Server(QuicConnectionProtocol):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.h3 = None
        self.requests = {}
        self.n = 0

    def quic_event_received(self, event):
        if isinstance(event, HandshakeCompleted):
            global connections
            connections += 1
            self.n = connections
            self.h3 = H3Connection(self._quic)
        if self.h3 is None:
            return
        for ev in self.h3.handle_event(event):
            if isinstance(ev, HeadersReceived):
                self.requests[ev.stream_id] = [dict(ev.headers), 0]
                if ev.stream_ended:
                    self.answer(ev.stream_id)
            elif isinstance(ev, DataReceived) and ev.stream_id in self.requests:
                self.requests[ev.stream_id][1] += len(ev.data)
                if ev.stream_ended:
                    self.answer(ev.stream_id)

    def head(self, sid, status, end=False, extra=()):
        hs = [(b":status", str(status).encode()), (b"x-backend", b"aioquic"), (b"x-conn", str(self.n).encode())]
        self.h3.send_headers(sid, hs + list(extra), end_stream=end)

    def answer(self, sid):
        headers, length = self.requests.pop(sid)
        method = headers.get(b":method", b"").decode()
        path = headers.get(b":path", b"").decode()
        authority = headers.get(b":authority", b"").decode()
        if path == "/echo":
            body = f"{method} {path} {length} authority={authority}".encode()
            self.head(sid, 200, extra=[(b"content-length", str(len(body)).encode())])
            self.h3.send_data(sid, body, end_stream=True)
        elif path.startswith("/big?n="):
            n = int(path.split("=", 1)[1])
            self.head(sid, 200)
            while n > 0:
                k = min(n, 16384)
                n -= k
                self.h3.send_data(sid, b"a" * k, end_stream=n == 0)
        elif path == "/trailers":
            self.head(sid, 200)
            self.h3.send_data(sid, b"body", end_stream=False)
            self.h3.send_headers(sid, [(b"grpc-status", b"0"), (b"x-sum", b"42")], end_stream=True)
        elif path.startswith("/status/"):
            self.head(sid, int(path.split("/")[2]), end=True)
        elif path == "/slow":
            asyncio.get_event_loop().call_later(3, self.late, sid)
            return
        else:
            self.head(sid, 404, end=True)
        self.transmit()

    def late(self, sid):
        self.head(sid, 200)
        self.h3.send_data(sid, b"slow", end_stream=True)
        self.transmit()


async def main():
    port, cert, key = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    config = QuicConfiguration(is_client=False, alpn_protocols=H3_ALPN)
    config.load_cert_chain(cert, key)
    await serve("127.0.0.1", port, configuration=config, create_protocol=Server, retry="--retry" in sys.argv)
    await asyncio.Future()


asyncio.run(main())
