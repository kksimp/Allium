"""An HTTP/3 client for tests/h3/run.sh, on aioquic: GETs each URL path on
127.0.0.1:PORT with SNI and :authority `localhost`, trusting CA, and prints
`STATUS BODY-LENGTH BODY-PREFIX` per request.

Usage: client.py PORT CA [OPTION...] PATH...
  --rounds N    ask for the paths N times, one round after another (the
                later rounds can use the QPACK dynamic table once Allium's
                SETTINGS arrived)
  --post N      send each request as a POST with a body of N bytes
  --stats       print `qpack-encoder-bytes N` last: the bytes the client's
                QPACK encoder stream sent (more than the stream type means it
                filled Allium's dynamic table)"""
import asyncio, sys
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.connection import QuicConnection


class Client(QuicConnectionProtocol):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.h3 = H3Connection(self._quic)
        self.waiting = {}
        self.encoder_bytes = 0
        encode = self.h3._encode_headers

        def counted(stream_id, headers):
            frame = encode(stream_id, headers)
            self.encoder_bytes = self._quic._streams[self.h3._local_encoder_stream_id].sender.next_offset
            return frame

        self.h3._encode_headers = counted

    def quic_event_received(self, event):
        for e in self.h3.handle_event(event):
            got = self.waiting.get(e.stream_id)
            if got is None:
                continue
            if isinstance(e, HeadersReceived):
                got["status"] = dict(e.headers).get(b":status", b"?").decode()
            elif isinstance(e, DataReceived):
                got["body"] += e.data
            if getattr(e, "stream_ended", False):
                got["done"].set_result(None)

    async def get(self, path, post=-1):
        sid = self._quic.get_next_available_stream_id()
        got = {"status": "?", "body": b"", "done": asyncio.get_event_loop().create_future()}
        self.waiting[sid] = got
        method = b"GET" if post < 0 else b"POST"
        self.h3.send_headers(sid, [(b":method", method), (b":scheme", b"https"),
                                   (b":authority", b"localhost"), (b":path", path.encode()),
                                   (b"user-agent", b"allium-tests-h3-client"),
                                   (b"x-allium-test", b"a value the QPACK encoder may keep in its table")],
                            end_stream=post < 0)
        if post >= 0:
            # In 16 KB DATA frames, as a browser uploads.
            body, at = b"p" * post, 0
            while at < len(body):
                self.h3.send_data(sid, body[at:at + 16384], end_stream=False)
                at += 16384
            self.h3.send_data(sid, b"", end_stream=True)
        self.transmit()
        await asyncio.wait_for(got["done"], 30)
        return got


async def main():
    port, ca, args = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
    rounds, stats, post, paths = 1, False, -1, []
    while args:
        a = args.pop(0)
        if a == "--rounds":
            rounds = int(args.pop(0))
        elif a == "--post":
            post = int(args.pop(0))
        elif a == "--stats":
            stats = True
        else:
            paths.append(a)
    cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="localhost")
    cfg.load_verify_locations(ca)
    # Over IPv4 on its own: aioquic's connect() needs IPv6, which some hosts lack.
    addr = ("127.0.0.1", port)
    loop = asyncio.get_running_loop()
    transport, c = await loop.create_datagram_endpoint(
        lambda: Client(QuicConnection(configuration=cfg)), remote_addr=addr)
    try:
        c.connect(addr)
        await c.wait_connected()
        for _ in range(rounds):
            results = await asyncio.gather(*[c.get(p, post) for p in paths])
            for r in results:
                print(r["status"], len(r["body"]), r["body"][:20].decode(errors="replace").replace("\n", " "))
        if stats:
            print("qpack-encoder-bytes", c.encoder_bytes)
        c.close()
        await c.wait_closed()
    finally:
        transport.close()


asyncio.run(main())
