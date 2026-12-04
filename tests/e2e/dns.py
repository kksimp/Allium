"""A DNS server for the discovery tests: answers SRV for _web._tcp.test
with two backends on 127.0.0.1, and A for web.test with 127.0.0.1.

    python3 dns.py PORT SRV_PORT_1 SRV_PORT_2
"""
import socket
import struct
import sys

port, p1, p2 = (int(a) for a in sys.argv[1:4])


def name(n):
    return b"".join(bytes([len(x)]) + x.encode() for x in n.split(".")) + b"\0"


def answer(q):
    qid, flags = struct.unpack("!HH", q[:4])
    i = 12
    labels = []
    while q[i]:
        labels.append(q[i + 1 : i + 1 + q[i]].decode())
        i += 1 + q[i]
    qname = ".".join(labels).lower()
    qtype = struct.unpack("!H", q[i + 1 : i + 3])[0]
    question = q[12 : i + 5]
    rrs = []
    if qname == "_web._tcp.test" and qtype == 33:
        for p in (p1, p2):
            rrs.append((33, struct.pack("!HHH", 10, 50, p) + name("127.0.0.1")))
    if qname == "web.test" and qtype == 1:
        rrs.append((1, bytes([127, 0, 0, 1])))
    out = struct.pack("!HHHHHH", qid, 0x8180, 1, len(rrs), 0, 0) + question
    for t, data in rrs:
        out += b"\xc0\x0c" + struct.pack("!HHIH", t, 1, 5, len(data)) + data
    return out


s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", port))
while True:
    q, addr = s.recvfrom(512)
    try:
        s.sendto(answer(q), addr)
    except Exception:
        pass
