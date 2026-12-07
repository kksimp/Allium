"""A WebSocket client over HTTP/3 (RFC 9220) for tests/h3/run.sh, on aioquic:
opens PATH on 127.0.0.1:PORT with extended CONNECT, sends N text messages and
prints each reply, then a plain GET of /hello on the same connection while the
WebSocket is open, then the WebSocket's close. Usage: ws.py PORT CA PATH N"""
import asyncio, os, struct, sys
from aioquic.asyncio import connect
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration


def ws_frame(opcode, payload):
    """A masked client frame (RFC 6455 5.2), payloads under 126 bytes."""
    mask = os.urandom(4)
    body = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return bytes([0x80 | opcode, 0x80 | len(payload)]) + mask + body


class Client(QuicConnectionProtocol):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.h3 = H3Connection(self._quic)
        self.streams = {}

    def stream(self, sid):
        loop = asyncio.get_event_loop()
        st = {"status": None, "head": loop.create_future(), "data": b"", "more": asyncio.Event(),
              "done": loop.create_future()}
        self.streams[sid] = st
        return st

    def quic_event_received(self, event):
        for e in self.h3.handle_event(event):
            st = self.streams.get(getattr(e, "stream_id", None))
            if st is None:
                continue
            if isinstance(e, HeadersReceived) and st["status"] is None:
                st["status"] = dict(e.headers).get(b":status", b"?").decode()
                st["head"].set_result(None)
            elif isinstance(e, DataReceived):
                st["data"] += e.data
                st["more"].set()
            if getattr(e, "stream_ended", False) and not st["done"].done():
                st["done"].set_result(None)
                st["more"].set()

    async def frame(self, st):
        """The next server frame on the WebSocket stream: (opcode, payload)."""
        while True:
            d = st["data"]
            if len(d) >= 2 and len(d) >= 2 + (d[1] & 127):
                n = d[1] & 127
                st["data"] = d[2 + n:]
                return d[0] & 15, d[2:2 + n]
            if st["done"].done():
                return None, b""
            st["more"].clear()
            await asyncio.wait_for(st["more"].wait(), 10)


async def main():
    port, ca, path, n = int(sys.argv[1]), sys.argv[2], sys.argv[3], int(sys.argv[4])
    cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="localhost")
    cfg.load_verify_locations(ca)
    async with connect("127.0.0.1", port, configuration=cfg, create_protocol=Client) as c:
        await asyncio.sleep(0.2)
        print("extended connect", c.h3._received_settings.get(8) if c.h3._received_settings else None)
        sid = c._quic.get_next_available_stream_id()
        ws = c.stream(sid)
        c.h3.send_headers(sid, [(b":method", b"CONNECT"), (b":protocol", b"websocket"), (b":scheme", b"https"),
                                (b":authority", b"localhost"), (b":path", path.encode()),
                                (b"sec-websocket-version", b"13")])
        c.transmit()
        await asyncio.wait_for(ws["head"], 10)
        print("websocket", ws["status"])
        for i in range(n):
            c.h3.send_data(sid, ws_frame(1, f"m{i}".encode()), end_stream=False)
            c.transmit()
            op, p = await c.frame(ws)
            print(p.decode())
        gid = c._quic.get_next_available_stream_id()
        page = c.stream(gid)
        c.h3.send_headers(gid, [(b":method", b"GET"), (b":scheme", b"https"), (b":authority", b"localhost"),
                                (b":path", b"/hello")], end_stream=True)
        c.transmit()
        await asyncio.wait_for(page["done"], 10)
        print("page", page["status"], page["data"].decode())
        c.h3.send_data(sid, ws_frame(8, struct.pack("!H", 1000)), end_stream=False)
        c.transmit()
        op, p = await c.frame(ws)
        print("close", op, struct.unpack("!H", p[:2])[0] if len(p) >= 2 else None)
        await asyncio.wait_for(ws["done"], 10)
        print("ended")


asyncio.run(main())
