"""A small authoritative DNS server for the DNS-01 tests (tests/acme/run.sh).

    dns_server.py PORT ZONE KEYNAME SECRET_BASE64

Answers UDP and TCP on 127.0.0.1:PORT for ZONE: SOA and NS at the apex, A
127.0.0.1 for every name, and the TXT records that dynamic updates (RFC
2136) put in place. An update must carry a valid TSIG signature with
KEYNAME (hmac-sha256); its reply is signed. Uses dnspython, an independent
implementation, to check Allium's and AIL's messages.
"""
import socket, struct, sys, threading
import dns.flags, dns.message, dns.name, dns.opcode, dns.rcode, dns.rdata, dns.rdataclass
import dns.rdatatype, dns.rrset, dns.tsig, dns.tsigkeyring

port, zone_text, keyname, secret = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
zone = dns.name.from_text(zone_text)
keyring = dns.tsigkeyring.from_text({keyname: ("hmac-sha256", secret)})
txt = {}  # name -> set of TXT strings
lock = threading.Lock()


def answer(wire):
    try:
        q = dns.message.from_wire(wire, keyring=keyring)
    except Exception as e:  # bad signature, malformed
        print("refused:", e, flush=True)
        if len(wire) < 12:
            return None
        # Header only: the same id and opcode, QR set, NOTAUTH (RFC 8945 5.2).
        flags = 0x8000 | (struct.unpack("!H", wire[2:4])[0] & 0x7800) | 9
        return wire[0:2] + struct.pack("!HHHHH", flags, 0, 0, 0, 0)
    r = dns.message.make_response(q)
    if q.opcode() == dns.opcode.UPDATE:
        if not q.had_tsig:
            r.set_rcode(dns.rcode.REFUSED)
            return r.to_wire()
        with lock:
            for rr in q.update:
                if rr.rdtype != dns.rdatatype.TXT:
                    continue
                key = rr.name.to_text().lower()
                deleting = getattr(rr, "deleting", None)
                if deleting == dns.rdataclass.ANY:
                    txt.pop(key, None)
                elif deleting == dns.rdataclass.NONE:
                    for rd in rr:
                        txt.get(key, set()).discard(b"".join(rd.strings).decode())
                else:
                    for rd in rr:
                        txt.setdefault(key, set()).add(b"".join(rd.strings).decode())
                print("update", key, sorted(txt.get(key, [])), flush=True)
        return r.to_wire()
    r.flags |= dns.flags.AA
    question = q.question[0]
    name, kind = question.name, question.rdtype
    soa = dns.rrset.from_text(zone, 60, "IN", "SOA", "ns1.%s admin.%s 1 60 60 600 60" % (zone, zone))
    if not name.is_subdomain(zone):
        r.set_rcode(dns.rcode.REFUSED)
    elif kind == dns.rdatatype.SOA and name == zone:
        r.answer.append(soa)
    elif kind == dns.rdatatype.NS and name == zone:
        r.answer.append(dns.rrset.from_text(zone, 60, "IN", "NS", "ns1.%s" % zone))
    elif kind == dns.rdatatype.A:
        r.answer.append(dns.rrset.from_text(name, 60, "IN", "A", "127.0.0.1"))
    elif kind == dns.rdatatype.TXT:
        with lock:
            values = sorted(txt.get(name.to_text().lower(), []))
        if values:
            r.answer.append(dns.rrset.from_text_list(name, 60, "IN", "TXT", ['"%s"' % v for v in values]))
        else:
            r.authority.append(soa)
    else:
        r.authority.append(soa)
    return r.to_wire()


def udp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", port))
    while True:
        data, peer = s.recvfrom(65535)
        out = answer(data)
        if out:
            s.sendto(out, peer)


def tcp_one(c):
    with c:
        while True:
            head = c.recv(2)
            if len(head) < 2:
                return
            n = struct.unpack("!H", head)[0]
            data = b""
            while len(data) < n:
                more = c.recv(n - len(data))
                if not more:
                    return
                data += more
            out = answer(data)
            if out:
                c.sendall(struct.pack("!H", len(out)) + out)


def tcp():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(16)
    while True:
        c, _ = s.accept()
        threading.Thread(target=tcp_one, args=(c,), daemon=True).start()


threading.Thread(target=udp, daemon=True).start()
tcp()
