# Security

## Status

Allium is in development and is not ready to face the internet. It has had
**no independent security audit**. That includes its TLS, QUIC, ACME and
cryptography code and the AIL standard library code it relies on. Allium
relies on its own test suites, fuzzing of every parser, and reports from
users.

Allium is written in AIL, which is memory-safe, and links no C library, so
whole classes of bugs common in web servers (buffer overflows, use after free)
cannot occur in its code. Logic errors, protocol mistakes and denial of
service can.

## Fuzzing

Every parser that reads input Allium does not control is fuzzed: each has a
property in [`fuzz.ail`](fuzz.ail) that `tools/fuzz.sh` runs as a
coverage-guided fuzzer, starting from real inputs of its format
(`tests/fuzz-seeds/`). A property checks more than "it does not crash": that
formatting keeps a file's meaning, that what is encoded decodes the same,
that a stream read in pieces reads as it does whole, and that limits hold.

| Input | From | Properties |
|---|---|---|
| `allium.conf`, `allium fmt`, the admin API's `POST /config`, HTTP providers | the operator, the admin API | `fuzz_parse`, `fuzz_parse_lines`, `fuzz_fmt`, `fuzz_admin_body`, `fuzz_line_diff` |
| nginx files (`allium import`) | the operator | `fuzz_nginx` |
| HTTP/1.1 request heads, bodies, chunked framing, paths, `Range`, dates, addresses | clients | `fuzz_http1_request`, `fuzz_http1_body_stream`, `fuzz_http1_head_end`, `fuzz_http1_path`, `fuzz_ranges`, `fuzz_dates_and_addresses`, `fuzz_traceparent` |
| HTTP/2: HPACK, the h2c `Upgrade` | clients | `fuzz_hpack`, `fuzz_h2c_upgrade` |
| HTTP/3 and QUIC: packets, Initial protection, frames, reassembly, transport parameters, QPACK, request streams | clients | `fuzz_quic_packets`, `fuzz_quic_initial`, `fuzz_quic_frames`, `fuzz_quic_reassembly`, `fuzz_h3`, `fuzz_h3_request`, `fuzz_h3_data_start`, `fuzz_qpack_dynamic` |
| PROXY protocol v1 and v2, TLS ClientHello (SNI) | load balancers, clients | `fuzz_proxy_header`, `fuzz_sni` |
| HTTP, FastCGI, SCGI and uwsgi replies; Redis replies | backends | `fuzz_http1_response`, `fuzz_fastcgi_records`, `fuzz_cgi_head`, `fuzz_redis_reply` |
| JWTs | clients | `fuzz_jwt` |
| Model replies (JSON, SSE, JSON lines), MCP messages, crawler user agents and IP ranges | model servers, MCP servers, clients | `fuzz_ai_usage`, `fuzz_sse`, `fuzz_mcp`, `fuzz_crawlers` |
| Docker labels, Kubernetes Ingresses | the container platform | `fuzz_docker_labels`, `fuzz_kube_ingress` |
| Certificates, keys, ACME renewal state, OCSP | the CA, the disk | `fuzz_acme_files`, `fuzz_ocsp_der` |
| MaxMind databases | the operator | `fuzz_geoip`, `fuzz_geoip_bytes` |

Three parsers live in the AIL standard library where Allium cannot reach
them from `fuzz.ail` (the HTTP/2 frame state machine, DNS replies for DNS-01,
and ACME's JSON); they are fuzzed from copies of those files. A crash in
either repository is a release blocker (v1 spec, section 3.10).

Fuzzing and the review that went with it in December 2026 found and fixed:

- **HPACK header bomb** (AIL `std.net.http2`, [kksimp/ail#2401](https://github.com/kksimp/ail/pull/2401)):
  a 16 KB HEADERS frame that names one 4 KB table entry thousands of times
  decoded to megabytes of fields, which were then joined in quadratic time.
  One request could take minutes of CPU. The AIL fix bounds header lists at
  the 64 KB Allium announces; Allium takes it with its next AIL pin. Allium
  itself now holds HTTP/2 and HTTP/3 fields to the same count and size
  limits as an HTTP/1.1 head.
- **HTTP/3 request bodies** were held whole, with no limit, until the
  request ended, and each DATA piece copied the body so far. Worse, every
  datagram copied the whole connection state, bodies included, so a 17 MB
  upload cost over three minutes of server CPU. Bodies now stream in, stop
  at the route's `max_body` (never past 16 MiB, as for HTTP/2) with a
  `413`, and are never copied; the same upload takes two seconds.
- **Quadratic reads**: an HTTP/1.1 body copied its buffer on every read (a
  64 MiB upload cost 20 s of CPU), and a head sent a byte at a time was
  rescanned whole for each byte. Both are now linear.
- **Provider configuration**: a `,` in a Kubernetes Ingress or Docker label
  path, a `*` before the end of a Docker label path, or a container address
  with an unpaired bracket, produced a configuration that did not parse, so
  one bad container or Ingress stopped every route from that provider from
  updating. Such paths and addresses are now passed over with a message.
- **nginx import**: a directive with no value, such as
  `proxy_next_upstream_tries ;`, crashed `allium import`. It is now an error
  with the line, as nginx itself reports it.

## Reporting a problem

Report a vulnerability privately through GitHub: on the repository's
**Security** tab, choose **Report a vulnerability**. Please do not open a
public issue for it. Include the Allium commit, the configuration, and the
requests that show the problem.

A problem in AIL itself (the compiler, runtime or standard library) belongs to
[kksimp/ail](https://github.com/kksimp/ail); report it there the same way.
