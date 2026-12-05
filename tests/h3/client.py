"""An HTTP/3 client for tests/h3/run.sh, on aioquic: GETs each URL path on
127.0.0.1:PORT with SNI and :authority `localhost`, trusting CA, and prints
`STATUS BODY-LENGTH BODY-PREFIX` per request. Usage: client.py PORT CA PATH..."""
import asyncio, sys
from aioquic.asyncio import connect
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration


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
                got["status"] = dict(e.headers).get(b":status", b"?").decode()
            elif isinstance(e, DataReceived):
                got["body"] += e.data
            if getattr(e, "stream_ended", False):
                got["done"].set_result(None)

    async def get(self, path):
        sid = self._quic.get_next_available_stream_id()
        got = {"status": "?", "body": b"", "done": asyncio.get_event_loop().create_future()}
        self.waiting[sid] = got
        self.h3.send_headers(sid, [(b":method", b"GET"), (b":scheme", b"https"),
                                   (b":authority", b"localhost"), (b":path", path.encode())], end_stream=True)
        self.transmit()
        await asyncio.wait_for(got["done"], 10)
        return got


async def main():
    port, ca, paths = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
    cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="localhost")
    cfg.load_verify_locations(ca)
    async with connect("127.0.0.1", port, configuration=cfg, create_protocol=Client) as c:
        results = await asyncio.gather(*[c.get(p) for p in paths])
        for r in results:
            print(r["status"], len(r["body"]), r["body"][:20].decode(errors="replace").replace("\n", " "))


asyncio.run(main())
