"""Writes a tiny MaxMind DB (format 2.0) for the end-to-end tests of
`geoip`: `mkmmdb.py OUT CIDR=CC ...`. IPv6 tree, IPv4 under ::/96, 24-bit
records, each network's data `{"country": {"iso_code": CC}}`."""
import ipaddress
import struct
import sys


def ctrl(t, size):
    if t <= 7:
        first = t << 5
        ext = b""
    else:
        first = 0
        ext = bytes([t - 7])
    if size < 29:
        return bytes([first | size]) + ext
    if size < 285:
        return bytes([first | 29]) + ext + bytes([size - 29])
    return bytes([first | 30]) + ext + struct.pack(">H", size - 285)


def enc(v):
    if isinstance(v, bool):
        return ctrl(14, int(v))
    if isinstance(v, str):
        b = v.encode()
        return ctrl(2, len(b)) + b
    if isinstance(v, int):
        b = v.to_bytes((v.bit_length() + 7) // 8, "big") if v else b""
        return ctrl(6 if v < 2**32 else 9, len(b)) + b
    if isinstance(v, dict):
        out = ctrl(7, len(v))
        for k, x in v.items():
            out += enc(k) + enc(x)
        return out
    if isinstance(v, list):
        out = ctrl(11, len(v))
        for x in v:
            out += enc(x)
        return out
    raise TypeError(v)


def build(nets):
    # nodes[i] = [left, right]; an int >= 0 is a node, ("d", off) data, None empty.
    nodes = [[None, None]]
    data = b""
    for cidr, cc in nets:
        n = ipaddress.ip_network(cidr)
        bits = int(n.network_address)
        plen = n.prefixlen
        if n.version == 4:
            plen += 96
        width = 128
        off = len(data)
        data += enc({"country": {"iso_code": cc}})
        node = 0
        for i in range(plen):
            bit = (bits >> (width - 1 - i)) & 1 if n.version == 6 else (
                0 if i < 96 else (bits >> (31 - (i - 96))) & 1)
            if i == plen - 1:
                nodes[node][bit] = ("d", off)
            else:
                nxt = nodes[node][bit]
                if not isinstance(nxt, int):
                    nodes.append([None, None])
                    nxt = len(nodes) - 1
                    nodes[node][bit] = nxt
                node = nxt
    count = len(nodes)
    tree = b""
    for l, r in nodes:
        for rec in (l, r):
            if rec is None:
                v = count
            elif isinstance(rec, int):
                v = rec
            else:
                v = count + 16 + rec[1]
            tree += v.to_bytes(3, "big")
    meta = enc({
        "node_count": count,
        "record_size": 24,
        "ip_version": 6,
        "database_type": "Allium-Test-Country",
        "binary_format_major_version": 2,
        "binary_format_minor_version": 0,
        "languages": ["en"],
    })
    return tree + b"\0" * 16 + data + b"\xab\xcd\xefMaxMind.com" + meta


if __name__ == "__main__":
    nets = [a.split("=") for a in sys.argv[2:]]
    with open(sys.argv[1], "wb") as f:
        f.write(build(nets))
