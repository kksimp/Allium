"""An HTTP/3 client for tests/h3/run.sh, on aioquic: GETs each URL path on
127.0.0.1:PORT with SNI and :authority `localhost`, trusting CA, and prints
`STATUS BODY-LENGTH BODY-PREFIX` per request.

Usage: client.py PORT CA [OPTION...] PATH...
  --rounds N    ask for the paths N times, one round after another (the
                later rounds can use the QPACK dynamic table once Allium's
                SETTINGS arrived)
  --stats       print `qpack-encoder-bytes N` last: the bytes the client's
                QPACK encoder stream sent (more than the stream type means it
                filled Allium's dynamic table); then `retries N`, the Retry
                packets that came before the handshake, and
                `largest-datagram N M`, the largest datagram from Allium
                and how many were over 1200 bytes
  --key-update  before each round after the first, update the 1-RTT keys,
                and after it print `key-phase N` (the client's key phase)
  --post N      POST a body of N bytes to each path instead of GET; a line
                ends in `stop-sending` when Allium asked the client to
                stop sending the body
  --open        with --post, leave the request stream open after the body
                (so only a reply that doesn't wait for its end comes)
  --migrate     before each round after the first, move to a new local port
                with a new connection id, closing the old socket, and after
                it print `moved`
  --wait S      wait at most S seconds for each GET's reply (10 by default)
  --zero-rtt N  first connect once and keep Allium's session ticket, then
                connect N more times with it, sending the requests in 0-RTT
                before the handshake is done; after each such round print
                `early accepted` or `early rejected` (the same ticket again
                is a replay, which Allium refuses early data for)"""
import asyncio, sys
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic import tls
from aioquic.quic.connection import QuicConnection
from aioquic.quic.events import StopSendingReceived


class Relay(asyncio.DatagramProtocol):
    """A new socket's datagrams, handed to the client's connection."""

    def __init__(self, client):
        self.client = client

    def datagram_received(self, data, addr):
        self.client.datagram_received(data, addr)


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

    def datagram_received(self, data, addr):
        self.largest = max(getattr(self, "largest", 0), len(data))
        if len(data) > 1200:
            self.over_1200 = getattr(self, "over_1200", 0) + 1
        super().datagram_received(data, addr)

    def quic_event_received(self, event):
        if isinstance(event, StopSendingReceived) and event.stream_id in self.waiting:
            self.waiting[event.stream_id]["stopped"] = True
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

    async def get(self, path, post=-1, open_=False):
        sid = self._quic.get_next_available_stream_id()
        got = {"status": "?", "body": bytearray(), "done": asyncio.get_event_loop().create_future()}
        self.waiting[sid] = got
        if post >= 0:
            self.h3.send_headers(sid, [(b":method", b"POST"), (b":scheme", b"https"),
                                       (b":authority", b"localhost"), (b":path", path.encode()),
                                       (b"content-length", str(post).encode())])
            try:
                self.h3.send_data(sid, b"p" * post, end_stream=not open_)
            except Exception:
                pass  # Allium may stop the stream before all of it went
            self.transmit()
            await asyncio.wait_for(got["done"], 20)
            return got
        self.h3.send_headers(sid, [(b":method", b"GET"), (b":scheme", b"https"),
                                   (b":authority", b"localhost"), (b":path", path.encode()),
                                   (b"user-agent", b"allium-tests-h3-client"),
                                   (b"x-allium-test", b"a value the QPACK encoder may keep in its table")],
                            end_stream=True)
        self.transmit()
        await asyncio.wait_for(got["done"], self.wait)
        return got


async def main():
    port, ca, args = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
    rounds, stats, key_update, migrate, post, open_, paths = 1, False, False, False, -1, False, []
    wait = 10.0
    zero_rtt = 0
    while args:
        a = args.pop(0)
        if a == "--rounds":
            rounds = int(args.pop(0))
        elif a == "--stats":
            stats = True
        elif a == "--key-update":
            key_update = True
        elif a == "--migrate":
            migrate = True
        elif a == "--post":
            post = int(args.pop(0))
        elif a == "--open":
            open_ = True
        elif a == "--wait":
            wait = float(args.pop(0))
        elif a == "--zero-rtt":
            zero_rtt = int(args.pop(0))
        else:
            paths.append(a)
    cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="localhost")
    cfg.load_verify_locations(ca)
    # Over IPv4 on its own: aioquic's connect() needs IPv6, which some hosts lack.
    addr = ("127.0.0.1", port)
    loop = asyncio.get_running_loop()
    if zero_rtt:
        await early_rounds(loop, cfg, addr, wait, zero_rtt, paths, post)
        return
    transport, c = await loop.create_datagram_endpoint(
        lambda: Client(QuicConnection(configuration=cfg)), remote_addr=addr)
    c.wait = wait
    try:
        c.connect(addr)
        await c.wait_connected()
        for n in range(rounds):
            if n > 0 and key_update:
                c._quic.request_key_update()
            if n > 0 and migrate:
                old = transport
                transport, _ = await loop.create_datagram_endpoint(lambda: Relay(c), remote_addr=addr)
                c._transport = transport
                c._quic.change_connection_id()
                old.close()
            results = await asyncio.gather(*[c.get(p, post, open_) for p in paths])
            for r in results:
                print(r["status"], len(r["body"]), r["body"][:20].decode(errors="replace").replace("\n", " "),
                      *(["stop-sending"] if r.get("stopped") else []))
            if n > 0 and key_update:
                print("key-phase", c._quic._cryptos[tls.Epoch.ONE_RTT].recv.key_phase)
            if n > 0 and migrate:
                print("moved")
        if stats:
            print("qpack-encoder-bytes", c.encoder_bytes)
            print("retries", c._quic._retry_count)
            print("largest-datagram", getattr(c, "largest", 0), getattr(c, "over_1200", 0))
        c.close()
        await c.wait_closed()
    finally:
        transport.close()


async def early_rounds(loop, cfg, addr, wait, n, paths, post):
    """Connects once for a session ticket, then `n` times with it, sending the
    requests in 0-RTT."""
    tickets = []
    transport, c = await loop.create_datagram_endpoint(
        lambda: Client(QuicConnection(configuration=cfg, session_ticket_handler=tickets.append)),
        remote_addr=addr)
    c.wait = wait
    try:
        c.connect(addr)
        await c.wait_connected()
        await c.get("/")
        for _ in range(100):
            if tickets:
                break
            await asyncio.sleep(0.02)
        c.close()
        await c.wait_closed()
    finally:
        transport.close()
    if not tickets:
        print("no session ticket")
        return
    print("ticket early-data", tickets[0].max_early_data_size is not None and tickets[0].max_early_data_size > 0)
    for _ in range(n):
        cfg.session_ticket = tickets[0]
        transport, c = await loop.create_datagram_endpoint(
            lambda: Client(QuicConnection(configuration=cfg)), remote_addr=addr)
        c.wait = wait
        try:
            c.connect(addr)
            # Sent at once: these requests go in 0-RTT packets.
            results = await asyncio.gather(*[c.get(p, post) for p in paths])
            for r in results:
                print(r["status"], len(r["body"]), r["body"][:20].decode(errors="replace").replace("\n", " "))
            print("early", "accepted" if c._quic.tls.early_data_accepted else "rejected")
            c.close()
            await c.wait_closed()
        finally:
            transport.close()


asyncio.run(main())
