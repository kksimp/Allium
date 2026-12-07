# Allium v1 specification

- **Status:** Agreed by the designer and merged (2026-12-04); implementation in progress
- **Date:** 2026-12-04
- **AIL baseline surveyed:** kksimp/ail `main` at 275f8d54

Allium is a web server, reverse proxy and load balancer written entirely in
AIL. This document is the agreed scope of v1: what ships, how it is
configured, how it is built, and the performance bar it must clear. Items
marked *(implementer's call)* were not decided by the designer and may be
changed in review.

## 1. Intent

Allium exists to be a server people choose to run in production: a drop-in
replacement for nginx on the day v1 ships, with the ease of Caddy and the
dynamic configuration of Traefik, and safer than all three because it is
memory-safe and contains no C. It is also the flagship demonstration that AIL
can build fast and efficient infrastructure software.

### Goals

1. **Replace nginx on day one** for the common deployments (section 8), with
   a converter from `nginx.conf`.
2. **Include Caddy's and Traefik's distinguishing features** (section 3):
   automatic HTTPS, live configuration from an API, Docker and Kubernetes,
   middleware chains, a dashboard.
3. **Match or beat tuned nginx on every benchmark row** (section 7). This is
   a hard release gate.
4. **Run on every platform AIL runs on:** Linux, macOS and Windows, on x86-64
   and ARM64 where AIL supports them, with the same features on each.
5. **Simple, intuitive, efficient configuration** in an AIL-like format
   (section 4).

### Non-goals

- A general application server or scripting runtime (no embedded Lua or
  JavaScript). Extensions are AIL modules compiled in (section 3.11).
- Platforms AIL does not target (32-bit, big-endian, macOS on x86-64).
- Byte-for-byte compatibility with nginx's configuration language. Migration
  is through `allium import` (section 4.6).

### Anti-goals (a release that does these has failed, whatever else works)

- Any C, C++, Rust or assembly outside what the AIL compiler itself emits;
  any linked C library (OpenSSL, zlib, PCRE).
- Publishing performance claims that the published benchmark table does not
  support. Docs say "fast and efficient", never "as fast as C".
- A configuration mistake that is accepted silently and changes behaviour.
  Every unknown name, conflict or ambiguity is an error with a line number.
- A reload that drops or resets in-flight connections.

## 2. Constraints

- **100% AIL.** Licence AGPL-3.0. Allium pins an AIL seed or `main` commit in
  `.ail-version`.
- **AIL changes go upstream, never patched locally.** A missing std module or
  std feature is built in a branch of kksimp/ail and opened as a pull request
  there. A language, compiler or runtime change is an issue on kksimp/ail;
  the AIL project builds it.
- **No AIL syntax changes.** Reserved words to avoid in identifiers: `error`,
  `par`, `any`, `with`, `unique`, `todo`.
- **Benchmarks** run on the designer's machines through the VM lease broker
  (section 7.3) or in cloud containers.

## 3. Feature scope

Everything below is in v1. The milestones in section 6 order the work; they
are not separate releases.

### 3.1 Protocols

- HTTP/1.0 and HTTP/1.1: keep-alive, pipelining, chunked transfer, `100
  Continue`, `Expect`, trailers, strict parsing that rejects request-smuggling
  ambiguities (conflicting `Content-Length`, `Transfer-Encoding` with
  `Content-Length`, bare CR, obsolete line folding).
- HTTP/2 over TLS (ALPN `h2`) and cleartext (h2c, prior knowledge and
  `Upgrade`), with flow control, prioritisation hints, and limits against
  rapid-reset and CONTINUATION floods.
- HTTP/3 over QUIC (RFC 9000, 9001, 9002, 9114, QPACK RFC 9204), advertised
  with `Alt-Svc`; connection migration; 0-RTT off by default.
- WebSocket proxying (HTTP/1.1 `Upgrade` and RFC 8441 over HTTP/2).
- gRPC proxying (HTTP/2 with trailers), including gRPC-Web translation.
- TCP and UDP stream proxying (nginx `stream` module equivalent), with TLS
  termination or SNI-based passthrough.
- PROXY protocol v1 and v2, both accepting and sending.

### 3.2 Static files

- Root and alias mapping, index files, directory listings (off by default;
  HTML and JSON).
- Try-files fallbacks (`try /$path /$path/ /index.html`) for single-page apps.
- `ETag`, `Last-Modified`, conditional requests, single and multiple byte
  ranges, precompressed `.br`, `.zst` and `.gz` neighbours.
- Zero-copy sending (`sendfile` on Linux and macOS, `TransmitFile` on
  Windows) and an open-file cache.
- MIME types built in, overridable.
- Path traversal, symlink escape and hidden-file rules safe by default.

### 3.3 Reverse proxy and load balancing

- Upstreams over HTTP/1.1, HTTP/2, h2c, HTTP/3, FastCGI (PHP-FPM), SCGI and
  uwsgi; Unix sockets and named pipes.
- Balancing: round-robin, weighted round-robin, least connections, least
  time, random with two choices, IP hash, consistent hash on any key, and
  first-available.
- Active health checks (HTTP, TCP, gRPC), passive health (failure counts),
  slow start, retries with budgets, circuit breakers, and timeouts per phase.
- Sticky sessions (cookie or key), weighted traffic splitting for canaries,
  and request mirroring.
- Connection pooling and keep-alive to upstreams; request and response
  buffering with limits, or streaming; `X-Forwarded-*` and `Forwarded`
  headers; header and path rewriting.
- Service discovery: DNS A/AAAA/SRV re-resolution, plus the providers in 3.8.

### 3.4 TLS

- TLS 1.3 and TLS 1.2 (ECDHE suites with AEAD only), server and upstream
  client.
- SNI with many certificates, ECDSA and RSA side by side, certificate reload
  without restart.
- Session tickets and resumption, OCSP stapling, client-certificate (mTLS)
  authentication, and HSTS.
- **Automatic HTTPS (Caddy):** ACME (RFC 8555) with HTTP-01, TLS-ALPN-01 and
  DNS-01 challenges; Let's Encrypt and ZeroSSL by default; renewal ahead of
  expiry with retries and back-off; on-demand certificates guarded by an ask
  endpoint; HTTP to HTTPS redirects on by default; a local CA for `localhost`
  and internal names.
- Certificate storage on disk by default, shareable across a cluster
  (section 3.9).

### 3.5 Request handling and middleware

Each site has an ordered middleware chain, as in Traefik. Built in:

- Redirects and rewrites (exact, prefix and regular expression), strip or add
  prefixes, header set, add and remove, response body substitution.
- Authentication: basic, forward auth to an external service, JWT
  verification, and OAuth2/OIDC login.
- Access control: IP allow and deny lists (CIDR), geo-blocking from a local
  database file, request method limits.
- Rate limiting (token bucket per key: IP, header, JWT claim), connection
  limits, request size and header size limits, slow-client timeouts.
- Compression on the fly: gzip, brotli and zstd, negotiated by
  `Accept-Encoding`.
- Custom error pages, maintenance mode, CORS, security headers.
- Server-side includes are out (non-goal); templated error pages are in.

### 3.6 Caching

- A proxy cache in memory and on disk with size limits and LRU eviction.
- Keys from any request variables; `Cache-Control`, `Vary` and `Expires`
  respected; `stale-while-revalidate`, `stale-if-error`; request coalescing
  so one miss fetches once; micro-caching (cache for one second).
- Purge by key or prefix through the admin API.

### 3.7 Observability

- Access logs in common, combined and JSON formats, or a custom template;
  per-site files; buffered writes; rotation by size or time.
- Error log with levels.
- Prometheus metrics endpoint and OpenTelemetry tracing (OTLP over HTTP).
- A built-in dashboard (Traefik) served by the admin listener: sites,
  routes, upstream health, certificates and live traffic.

### 3.8 Dynamic configuration (Traefik)

All sources produce the same structured model (section 5.2). Changes apply
atomically without dropping connections.

- **File:** `allium.conf`, watched for changes.
- **Admin API:** JSON over HTTP on a separate listener (local socket by
  default), to read, replace or patch the config.
- **Docker:** container labels, through the Docker Engine API socket.
- **Kubernetes:** Ingress and Gateway API resources, as an ingress controller.
- **Key-value and discovery:** Consul, etcd and Redis, and any HTTP endpoint
  that serves the JSON model.

### 3.9 Operations

- `allium run`, `allium check` (validate without starting), `allium fmt`,
  `allium import nginx.conf`, `allium reload`, `allium stop`, `allium version`.
- Graceful reload and graceful shutdown; binary upgrade without dropping
  the listening sockets (socket handoff).
- Binding to ports below 1024 then dropping privileges (Unix); running as a
  systemd service, a launchd daemon and a Windows service.
- Multi-core by default; `SO_REUSEPORT` where it helps.
- Clustering for ACME: certificate storage and locks shared through a
  directory or a key-value provider, so several Allium nodes share
  certificates.

### 3.10 Security and distribution

- Every parser (config, HTTP/1.1, HPACK, QPACK, HTTP/2 and QUIC frames,
  PROXY protocol, FastCGI, ACME JSON) is fuzzed continuously in cloud
  containers; crashes are release blockers.
- Privilege drop after binding (3.9), safe defaults for every limit, and a
  `SECURITY.md` with a private reporting route.
- One static binary per platform (no runtime dependencies) and an official
  container image. Publishing either needs the designer's approval each time.

### 3.11 Extensions

Custom middleware, upstream protocols and providers are AIL modules that
implement a published interface. `allium build --with path/or/repo` compiles
a custom binary, as `xcaddy` does for Caddy. No runtime-loaded plugins.

### 3.12 AI-first features

Added by the designer on 2026-12-04. Provider-neutral throughout: OpenAI-,
Anthropic- and other provider-style APIs are equally supported, recognised by
response shape, with a mapping table for new providers.

- **LLM-aware proxying:** unbuffered streaming of Server-Sent Events and
  token streams (no response buffering on these routes), long-generation
  timeouts separate from ordinary request timeouts, and a balancing policy
  for model backends by queue depth or reported load (a backend header or
  metrics endpoint).
- **Token-based rate limits and quotas** per API key: usage parsed from
  responses (OpenAI-style `usage`, Anthropic-style `usage` with input and
  output tokens, streamed final events), counted in windows, and enforced
  before the next request.
- **Semantic response caching:** exact-match on a normalised request by
  default; similarity matching is opt-in and needs an embeddings endpoint
  the operator names.
- **MCP gateway:** route, authenticate, rate-limit and log Model Context
  Protocol servers and other agent tool servers (Streamable HTTP and SSE
  transports), with per-tool allow lists.
- **AI crawler controls:** recognise AI crawlers by published user agents and
  IP ranges, and allow, block or require payment (HTTP 402) per site;
  generated `robots.txt` and `llms.txt`.
- **Offline configuration assistant:** `allium explain` describes in plain
  language what a config or a single route does; `allium suggest` proposes
  fixes and settings for a described goal. Rule-based and offline; no model
  or network call.
- **Agent-safe operations:** structured JSON event logs, and an admin API
  with dry-run (validate and diff without applying) and rollback to any of
  the last N configs.

### 3.13 Differentiators to state in the README

- Memory-safe and no C anywhere in the binary, including TLS, QUIC,
  compression and the regular-expression engine.
- nginx's performance, Caddy's automatic HTTPS and Traefik's dynamic
  configuration in one binary.
- Configuration errors with line numbers and fix suggestions; `allium check`
  before every reload.
- First-class Windows, where nginx's build is limited.
- The full benchmark table published, losses included.

## 4. Configuration format

### 4.1 Principles

- AIL-like: indentation for nesting, `#` comments, one setting per line as
  `name value...`. It is data, not an AIL program, so it reloads in
  milliseconds and round-trips with the admin API and providers.
- **Secure and useful defaults.** A site named by a domain gets HTTPS
  automatically; a site with only a port does not.
- **Most specific match wins**, by fixed rules (exact host, then wildcard
  host; exact path, then longest prefix, then pattern). Order in the file
  never changes routing.
- **Errors point at the line** and suggest a fix:
  `allium.conf:9:5: unknown setting "balence"; did you mean "balance"?`

### 4.2 Example

```
# allium.conf
example.com, www.example.com
    root /srv/site
    redirect www.example.com -> example.com

api.example.com
    proxy /v1/* -> app1:8080, app2:8080
        balance least-conn
        health /healthz every 10s
    limit 100/min per ip

:8080
    tls off
    files /var/www
```

### 4.3 Shape

- A top-level block is a **site**: one or more hosts and/or `:port`
  addresses, comma-separated. A `global` block holds server-wide settings
  (admin listener, ACME email, log defaults, providers).
- Inside a site: settings, and **route** blocks introduced by a path pattern
  (`/api/*`) or a matcher (`when header X-Beta = 1`).
- Values: words, quoted strings, numbers with units (`10s`, `64kb`,
  `100/min`), lists separated by commas, and `->` for "goes to".
- Named reusable pieces: `upstream NAME` and `chain NAME` (middleware) blocks
  defined once, used by name.
- Environment variables as `env.NAME`; includes with `include path/*.conf`.

The full grammar (EBNF), the list of settings and each setting's types and
defaults are the first deliverable of milestone M1 *(implementer's call)*.

### 4.4 Formatter

`allium fmt` rewrites a file in one canonical layout, as `ail fmt` does for
AIL.

### 4.5 Structured model

Every source compiles to one typed model (sites, routes, upstreams, chains,
certificates, globals). Its JSON form is what the admin API serves and
accepts, and what providers produce. Configs are validated in full before
they replace the running one.

### 4.6 nginx import

`allium import nginx.conf` writes an `allium.conf`, keeping comments where it
can, and prints every directive it could not map with its line number. Its
coverage target is the five reference configs of section 8 plus the
directives they use.

## 5. Architecture

### 5.1 Concurrency

One plain AIL task per connection (and per HTTP/2 or HTTP/3 stream where a
handler needs one), written as straight-line code. Scaling to tens of
thousands of connections comes from the AIL runtime parking tasks on I/O
instead of holding a thread: [kksimp/ail#2224](https://github.com/kksimp/ail/issues/2224).
Allium does not hand-write an event loop.

**Approaches considered** (designer chose A on 2026-12-04):

- **A. Task per connection, plus the runtime change (chosen).** Readable code
  in AIL's colorless-task style; every AIL server gains, not only Allium.
  Risk: the benchmark gate waits on the AIL runtime.
- **B. An event loop inside Allium** on an exposed readiness API. nginx's
  design, independent of the runtime, but several times the code, harder to
  read, against AIL's no-async design, and every module (TLS, HTTP/2, QUIC,
  proxy, ACME) would be a hand-written state machine. Rejected.
- **C. Start with A, switch to B if the runtime change stalls.** Switching
  late means rewriting every module. Rejected as a plan; A's risk is
  tracked instead.

### 5.2 Modules *(implementer's call)*

`config` (parser, model, validation, fmt, import), `listen` (listeners,
TLS, QUIC, PROXY protocol), `http1`, `h2`, `h3`, `route`, `mw` (middleware),
`files`, `proxy` (upstreams, balancing, health), `cache`, `acme`, `provider`
(file, api, docker, k8s, kv), `admin` (API, dashboard, metrics), `log`,
`cli`. Each has its own tests; protocol modules are tested against reference
clients (curl, h2load, quiche or ngtcp2 clients for HTTP/3) in cloud
containers.

### 5.3 Reuse of AIL std

Allium uses `std.net` (`listen`, `Conn`, TLS), `std.net.http2`,
`std.compress`, `std.fs`, `std.regex`, `std.json`, `std.time`, `std.os`
signals and `std.fs.map` where they meet the gate. Where a std piece buffers
whole bodies or lacks a feature, the gap is fixed in std (section 5.4)
rather than worked around privately.

### 5.4 AIL dependencies

| Need | Where | Kind |
|---|---|---|
| Tasks park on I/O; thousands of small stacks | runtime | issue [#2224](https://github.com/kksimp/ail/issues/2224) |
| `sendfile`/`TransmitFile`, streaming request and response bodies in `std.net` | std | PR to kksimp/ail |
| TLS 1.2, SNI multi-cert, session tickets, OCSP stapling, mTLS, cert from bytes | std (`std.net` TLS) | PR |
| QUIC transport and HTTP/3 | std (`std.net.quic`, `std.net.http3`) | PR |
| ACME client | std (`std.net.acme`) | PR |
| `SO_REUSEPORT`, privilege drop, socket handoff to a new process, Windows service | std (`std.net`, `std.os`) | PR, or issue if the runtime must change |
| Unix sockets and Windows named pipes as `Conn` | std | PR, or issue |

Each is filed when the milestone that needs it starts, with the exact API
Allium needs. Runtime items found later are issues.

## 6. Milestones

Each milestone ends runnable, tested and benchmarked against nginx on the
rows it affects. None is a release.

| | Milestone | Contents |
|---|---|---|
| M0 | Skeleton | repo layout, `.ail-version` pin, CLI, test harness, benchmark harness and nginx baseline numbers |
| M1 | Config | grammar, parser, model, validation, `check`, `fmt`, error messages |
| M2 | Static server | HTTP/1.1, sites, static files, sendfile, logs, graceful reload |
| M3 | TLS and HTTP/2 | TLS 1.3/1.2, SNI, tickets, OCSP, mTLS; HTTP/2 |
| M4 | Proxy | upstreams, balancing, health, WebSocket, gRPC, FastCGI/SCGI/uwsgi, stream proxy, PROXY protocol |
| M5 | Middleware | the 3.5 list, compression, caching, the AI-first features of 3.12 (with `allium explain` and `suggest` in M9) |
| M6 | Automatic HTTPS | ACME, on-demand TLS, local CA, cluster storage |
| M7 | Dynamic config | admin API, file watch, Docker, Kubernetes, KV providers, dashboard, metrics, tracing |
| M8 | HTTP/3 | QUIC, HTTP/3, Alt-Svc |
| M9 | Migration and ops | `allium import`, services on three OSes, binary upgrade, extensions build |
| M10 | Gate | full benchmark table on every row, the section 8 acceptance suite, docs |

## 7. Performance gate

### 7.1 Rule

**v1 ships only when Allium matches or beats the fastest existing tool on
every row**, on Linux x86-64 (designer, 2026-12-04). Each row is measured
against every tool listed for it, and the best of them is the baseline: not
only nginx, but whichever comparable server, proxy or gateway is fastest at
that job. "Matches" means Allium's median is within the measured run-to-run
spread of the baseline's median, and never more than 2% worse
*(implementer's call on the tolerance)*. The same table is also run on macOS
ARM64 and Windows and published, as information.

### 7.2 Rows

| # | Workload | Load tool | Metric | Compared with |
|---|---|---|---|---|
| 1 | 1 KB static file, HTTP/1.1 keep-alive, 256 connections | wrk | requests/s, p99 latency | nginx, H2O, OpenLiteSpeed, Caddy |
| 2 | 100 MB static file | wrk | throughput | nginx, H2O, OpenLiteSpeed |
| 3 | Reverse proxy to a minimal upstream, HTTP/1.1 | wrk | requests/s, p99 | HAProxy, nginx, Envoy, Traefik, Caddy |
| 4 | New TLS 1.3 connections, ECDSA P-256 | h2load (one request per connection) | handshakes/s | HAProxy, nginx, H2O (each with its fastest supported TLS library) |
| 5 | HTTP/2 over TLS, 100 streams per connection | h2load | requests/s, p99 | H2O, nginx, Envoy, HAProxy |
| 6 | 10,000 idle keep-alive connections | custom client | server memory (RSS) | nginx, HAProxy, H2O |
| 7 | 1,000 slowloris clients plus row 1's load | custom client plus wrk | row 1's requests/s and p99 kept | nginx, HAProxy |
| 8 | HTTP/3, 100 streams per connection | h2load (HTTP/3 build) | requests/s, p99 | H2O, OpenLiteSpeed, nginx, Caddy |
| 9 | Proxy cache hit, 1 KB object | wrk | requests/s, p99 | Varnish, nginx |
| 10 | On-the-fly gzip and brotli of a 100 KB HTML file | wrk | requests/s | nginx, H2O, Caddy |
| 11 | Load balancing across 8 upstreams, least connections | wrk | requests/s, p99 | HAProxy, Envoy, nginx |
| 12 | TCP stream proxy, 1 MB transfers | custom client | throughput, connections/s | HAProxy, nginx |
| 13 | WebSocket proxy, 10,000 connections echoing | custom client | messages/s, p99, RSS | HAProxy, nginx, Envoy |
| 14 | gRPC proxy, unary and streaming | ghz | requests/s, p99 | Envoy, nginx |
| 15 | Config change applied (1,000 routes) | custom client | time to apply, requests failed during it (must be 0) | Traefik, Caddy, Envoy, HAProxy |
| 16 | LLM token-stream proxying, 1,000 concurrent streams | custom client against a mock model server | time to first byte added, p99 inter-token delay added | LiteLLM, Envoy AI Gateway, Kong AI Gateway |
| 17 | Token rate limiting per key, 10,000 keys | wrk | requests/s, p99 | LiteLLM, Kong AI Gateway |
| 18 | MCP gateway, tool calls proxied | custom client | calls/s, p99 | the fastest open-source MCP gateway at M10 |
| 19 | Rate limiting per IP, 100,000 IPs | wrk | requests/s, p99 | nginx, HAProxy, Envoy |

The tool list per row is a starting point *(implementer's call)*. Before
the gate run (M10), each row is re-checked for a faster open-source tool,
and one is added if it exists. A tool is configured per its own tuning
guide, by someone reading its documentation, and its config is committed.

### 7.3 Method

- **Server:** the ail-linux VM (4 vCPU, 9 GB), reached only through the
  lease broker (`vmlease.py request linux --project allium`), released when
  the run ends. Every tool runs one after the other on the same lease.
- **Load:** Evas-PC (Ryzen 9 5900X, Windows 11; wrk and h2load run in WSL2).
  Allium lanes have the designer's standing access to it. Gigabit Ethernet
  caps near 115 MB/s, which a 1 KB row can fill, so the gate numbers come
  from one host with the server pinned to 4 cores and the load generator on
  separate cores (Evas-PC under WSL2), where the server, not the network, is
  the bottleneck. The LAN setup (ail-linux server, Evas-PC load) is run as a
  cross-check *(implementer's call)*. A row whose result is capped by the
  network or the load generator is invalid and re-run.
- **Same conditions:** every tool gets the same cores, the same logging
  setting, the same files and upstreams, and current stable releases.
- **Runs:** warm-up, then 5 runs of 30 s per row; medians and spread
  reported; raw output committed under `bench/results/DATE/`.
- **Harness:** one script, `bench/run.sh`, that sets itself up and installs
  each compared tool in a container.

### 7.4 When a row cannot pass

The gate does not bend. If a row fails because of the AIL compiler or
runtime (for example code generation for AES, carry-less multiply or vector
compression loops, garbage-collection pauses at p99), the gap is filed as an
issue on kksimp/ail with the measurement, and v1 waits for it. AIL's runtime
already has hardware AES and SHA paths (`tls_aes_hw.ail`, `hash_sha_hw.ail`)
and a pool that uses every core; each row's profile names the AIL piece
that limits it.

### 7.5 Benchmarks during development

Each milestone runs the rows its features touch, against the same tools, so
regressions and losing rows show up early rather than at M10.

## 8. Acceptance: "replaces nginx on day one"

Five reference nginx configs, each with a test suite of requests and expected
responses (status, headers, body):

1. Static site with HTTPS, `www` redirect and caching headers.
2. Single-page app with `try_files` fallback and an API proxied under `/api`.
3. Reverse proxy with load balancing, health checks and WebSocket.
4. PHP site through PHP-FPM (FastCGI).
5. TLS-terminating TCP stream proxy plus a rate-limited API.

v1 passes when, for each: `allium import` converts the nginx config with no
unmapped directives, and the converted config passes the same suite that
nginx passes. Hand-written Allium configs for the five go in `examples/`.

The reference configs target open-source nginx, so the suite needs no paid
licence. nginx Plus features (active health checks, the API) are tested by
Allium's own suites, and `allium import` maps their Plus directives where it
can *(implementer's call)*.

## 9. Left to the implementer

- The full grammar and setting list (M1), module boundaries, file layout.
- Default timeouts and limits, chosen to be at least as safe as nginx's.
- Exact admin API routes and JSON schema.
- Which DNS providers DNS-01 supports first (at least Cloudflare and
  RFC 2136).

## 10. Decisions and open questions

- **Security review** (designer, 2026-12-04): no paid external audit for
  v1. Allium relies on user testing, the fuzzing of section 3.10 and its own
  test suites, and states its gaps plainly: the README and `SECURITY.md` say
  that the TLS, QUIC, ACME and crypto code (Allium's and AIL's) has not had an
  independent audit.
- **AIL pins** (designer, 2026-12-04): during development Allium may pin an
  unmerged kksimp/ail branch commit while its std PRs wait for the AIL gate.
  Any release pins a published seed or a `main` commit.
- **Where benchmarks run** (designer, 2026-12-04): correctness on the
  ail-linux VM; numbers, including the gate, on Evas-PC under WSL2 with more
  runs (`bench/run.sh --gate`); a cloud container only if WSL2's run-to-run
  spread cannot be brought under the 2% of section 7.1. See
  [benchmarks.md](benchmarks.md#the-gate-run).
- **Open:** if AIL issue #2224 is not resolved, rows 6, 7 and 13 cannot pass
  and v1 cannot ship. Who builds it and when is the AIL project's call;
  milestones M1 to M9 do not wait for it, only the gate does. Re-check its
  status at the start of each milestone.
