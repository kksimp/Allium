#!/usr/bin/env python3
"""Writes tests/fuzz-seeds/: starting inputs for the fuzz properties in fuzz.ail.

Each found-* file there is an input that once failed, kept so every run
replays it first.

Random bytes rarely make a request line or a JSON document, so each property
starts from real inputs of its format and mutates from there. tools/fuzz.sh
copies these into the corpus before every run. Run after adding a property:

    python3 tools/fuzz-seeds.py
"""
import base64, glob, hashlib, hmac, json, os, shutil, struct

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(root, "tests", "fuzz-seeds")


def tok(v):
    """One argument as corpus lines (test.fuzz.3); a list is its length, then its elements."""
    if isinstance(v, list):
        return "\n=".join([str(len(v))] + [tok(x) for x in v])
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, bytes):
        return v.hex()
    return v.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r")


seeds = {}


def seed(name, *args):
    seeds.setdefault(name, []).append("".join("=" + tok(a) + "\n" for a in args))


def read(p):
    with open(os.path.join(root, p), encoding="utf-8") as f:
        return f.read()


# Configuration files and nginx files.
for p in sorted(glob.glob(os.path.join(root, "tests/cli/data/*.conf"))) + sorted(glob.glob(os.path.join(root, "bench/tools/allium/*.conf"))):
    text = read(os.path.relpath(p, root))
    if "nginx" in os.path.basename(p):
        seed("fuzz_nginx", text)
        continue
    seed("fuzz_parse", text)
    seed("fuzz_fmt", text)
    seed("fuzz_admin_body", text)
for p in sorted(glob.glob(os.path.join(root, "tests/nginx/*.conf"))):
    seed("fuzz_nginx", read(os.path.relpath(p, root)))
seed("fuzz_admin_body", '{"sites":[{"address":"example.com","settings":[],"routes":[]}]}')
seed("fuzz_line_diff", "a\nb\nc\n", "a\nc\nd\n")

# HTTP/1.1 requests, bodies and backend replies.
reqs = [
    b"GET / HTTP/1.1\r\nHost: example.com\r\n\r\n",
    b"GET /a/../b/%2e%2e/c?x=1 HTTP/1.1\r\nHost: example.com:8080\r\nAccept: */*\r\n\r\n",
    b"POST /up HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhelloGET / HTTP/1.1\r\nHost: a\r\n\r\n",
    b"POST /c HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5;x=y\r\nhello\r\n0\r\nT: v\r\n\r\n",
    b"PUT /e HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 3\r\n\r\nabc",
    b"GET http://example.com/abs HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n",
    b"\r\nGET / HTTP/1.0\nHost: a\n\n",
    b"OPTIONS * HTTP/1.1\r\nHost: a\r\nContent-Length: 0\r\n\r\n",
    b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n",
]
for r in reqs:
    seed("fuzz_http1_request", r)
seed("fuzz_http1_body_stream", b"5\r\nhello\r\n3;ext\r\nabc\r\n0\r\n\r\n", True, 0)
seed("fuzz_http1_body_stream", b"hello world", False, 11)
resps = [
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"HTTP/1.0 404 Not Found\r\nConnection: close\r\n\r\ngone",
    b"HTTP/1.1 304 Not Modified\r\nETag: \"x\"\r\n\r\n",
    b"Status: 302 Found\r\nLocation: /x\r\nContent-Type: text/html\r\n\r\nbody",
]
for r in resps:
    seed("fuzz_http1_response", r, False)
seed("fuzz_cgi_head", b"Status: 404 Not Found\r\nContent-Type: text/plain\r\n\r\n")
for p in ["/", "/a/b/../c", "/%2e%2e/etc/passwd", "/a%2Fb%20c/", "/./x/.", "/caf%C3%A9", "/%00"]:
    seed("fuzz_http1_path", p)

def fcgi(kind, content, pad=0):
    return struct.pack(">BBHHBB", 1, kind, 1, len(content), pad, 0) + content + b"\0" * pad
seed("fuzz_fastcgi_records", fcgi(6, b"Status: 200 OK\r\nContent-Type: text/plain\r\n\r\nhi", 3) + fcgi(7, b"warn") + fcgi(6, b"") + fcgi(3, b"\0" * 8))
for h in ["bytes=0-99", "bytes=-500", "bytes=9500-", "bytes=0-0,-1", "bytes= 1-2 , 4-5"]:
    seed("fuzz_ranges", h, 10000)
seed("fuzz_dates_and_addresses", "Sun, 06 Nov 1994 08:49:37 GMT", "192.0.2.0/24")
seed("fuzz_dates_and_addresses", "2001:db8::1", "2001:db8::/32")
seed("fuzz_dates_and_addresses", "::ffff:10.1.2.3", "10.0.0.0/8")
seed("fuzz_traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")

# PROXY protocol, ClientHello, Redis.
seed("fuzz_proxy_header", b"PROXY TCP4 192.0.2.1 198.51.100.1 56324 443\r\nGET / HTTP/1.1\r\n\r\n")
seed("fuzz_proxy_header", b"PROXY TCP6 2001:db8::1 2001:db8::2 4000 443\r\n")
v2 = b"\r\n\r\n\x00\r\nQUIT\n" + bytes([0x21, 0x11]) + struct.pack(">H", 12) + bytes([192, 0, 2, 1, 198, 51, 100, 1]) + struct.pack(">HH", 56324, 443)
seed("fuzz_proxy_header", v2 + b"rest")
name = b"example.com"
sni = struct.pack(">HBH", len(name) + 3, 0, len(name)) + name
ext = struct.pack(">HH", 0, len(sni)) + sni
body = b"\x03\x03" + b"\x11" * 32 + b"\x00" + b"\x00\x02\x13\x01" + b"\x01\x00" + struct.pack(">H", len(ext)) + ext
hs = b"\x01" + len(body).to_bytes(3, "big") + body
seed("fuzz_sni", b"\x16\x03\x01" + struct.pack(">H", len(hs)) + hs)
for r in [b"+OK\r\n", b"$5\r\nhello\r\n", b"$-1\r\n", b":42\r\n", b"-ERR no\r\n"]:
    seed("fuzz_redis_reply", r)

# HPACK (RFC 7541 C.3.1 and C.4.1), QPACK and HTTP/3 frames.
seed("fuzz_hpack", bytes.fromhex("828684410f7777772e6578616d706c652e636f6d"), bytes.fromhex("828684be58086e6f2d6361636865"))
seed("fuzz_hpack", bytes.fromhex("828684418cf1e3c2e5f23a6ba0ab90f4ff"), bytes.fromhex("8286"))
seed("fuzz_h3", bytes.fromhex("0000d1d75f1c0f7777772e6578616d706c652e636f6d"))
seed("fuzz_h3", bytes.fromhex("01040000d1"))
seed("fuzz_h3_request", bytes.fromhex("0000d1d75f1c0f7777772e6578616d706c652e636f6d"), [":path"], ["/"])
h3hdr = bytes.fromhex("0000d1d75f1c0f7777772e6578616d706c652e636f6d")
h3s = b"\x01" + bytes([len(h3hdr)]) + h3hdr + b"\x00\x05hello" + b"\x00\x03abc" + b"\x21\x00"
seed("fuzz_h3_data_start", h3s[2 + len(h3hdr):])
seed("fuzz_http1_head_end", reqs[1], [5, 9, 2, 15, 15, 15, 15, 15])
seed("fuzz_h2c_upgrade", "AAMAAABkAARAAAAAAAIAAAAA", ["host", "user-agent"], ["example.com", "curl"])

# QUIC: the client Initial of RFC 9001 A.2 and its transport parameters.
seed("fuzz_quic_packets", bytes.fromhex(
    "c000000001088394c8f03e5157080000449e7b9aec34d1b1c98dd7689fb8ec11"
    "d242b123dc9bd8bab936b47d92ec356c0bab7df5976d27cd449f63300099f399"
    "1c260ec4c60d17b31f8429157bb35a1282a643a8d2262cad67500cadb8e7378c"))
seed("fuzz_quic_frames", bytes.fromhex("060040f1010000ed0303ebf8fa56f12939b9584a3896472ec40bb863cfd3e868") + bytes.fromhex("02000000000a00") + bytes.fromhex("01"))

# JWT (HS256 under the property's key), SSE, model usage, MCP, crawlers.
def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
hdr = b64u(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
cl = b64u(json.dumps({"sub": "u1", "exp": 1800000000, "nbf": 1600000000}, separators=(",", ":")).encode())
sig = b64u(hmac.new(b"fuzz-key", f"{hdr}.{cl}".encode(), hashlib.sha256).digest())
seed("fuzz_jwt", f"{hdr}.{cl}.{sig}")
seed("fuzz_jwt", f"{b64u(b'{\"alg\":\"none\"}')}.{cl}.")
seed("fuzz_sse", b"event: endpoint\ndata: /messages?sessionId=abc\n\n: keep-alive\n\nid: 7\nretry: 1000\ndata: a\ndata: b\r\n\r\n", [3, 10, 1, 40])
openai = json.dumps({"id": "x", "choices": [], "usage": {"prompt_tokens": 12, "completion_tokens": 34, "total_tokens": 46}}).encode()
anth = json.dumps({"type": "message", "usage": {"input_tokens": 5, "output_tokens": 7}}).encode()
seed("fuzz_ai_usage", openai, 0)
seed("fuzz_ai_usage", b"data: " + anth + b"\n\ndata: [DONE]\n\n", 1)
seed("fuzz_ai_usage", json.dumps({"model": "m", "eval_count": 9, "prompt_eval_count": 3}).encode() + b"\n", 2)
seed("fuzz_mcp", json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "search", "arguments": {}}}), "message")
seed("fuzz_mcp", json.dumps([{"jsonrpc": "2.0", "id": 2, "result": {"tools": [{"name": "a"}, {"name": "b"}]}}]), "endpoint")
seed("fuzz_crawlers", "Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)", "gptbot 20.15.240.64/28, 52.230.152.0/24 # OpenAI\nclaudebot 2600:1f28::/32\n")

# Provider labels and Ingresses.
seed("fuzz_docker_labels", "example.com, www.example.com", "/api/*", "8080", "172.17.0.2", "running")
seed("fuzz_kube_ingress", "default", "app.example.com", "/api", "web", 80, "Prefix")

# Certificates: the OCSP test chain in server/ocsp.ail, as PEM and as DER.
src = read("server/ocsp.ail")
chain = "\n".join(l.strip().strip('",') for l in src[src.index("TEST_CHAIN := ["):].split("]")[0].splitlines()[1:]) + "\n"
der = base64.b64decode("".join(chain.split("-----END CERTIFICATE-----")[0].splitlines()[1:]))
seed("fuzz_ocsp_der", der, chain)
seed("fuzz_acme_files", der, chain)
seed("fuzz_acme_files", der, json.dumps({"names": ["example.com"], "not_before": 0, "not_after": 0, "failures": 0, "next_try": 0}))

# Inputs that once failed (found-*, copied from a crash file) are kept as
# they are; everything else here is rewritten.
for d in glob.glob(os.path.join(out, "*")):
    for f in glob.glob(os.path.join(d, "seed-*")):
        os.remove(f)
for name, files in sorted(seeds.items()):
    d = os.path.join(out, name)
    os.makedirs(d, exist_ok=True)
    for i, text in enumerate(files):
        with open(os.path.join(d, f"seed-{i + 1}"), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
print(f"wrote {sum(len(v) for v in seeds.values())} seeds for {len(seeds)} properties in {os.path.relpath(out, root)}")
