# Reverse proxy

`proxy` sends a request to one of a group of backends and passes the reply
back to the client. This page describes what the proxy does today: picking a
backend, retries, health checks, connection reuse and the headers it sends,
then WebSocket, LLM backends, the MCP gateway, the PROXY protocol, stream
blocks and FastCGI.
Settings are listed in [config.md](config.md#settings); serving in general is
in [serving.md](serving.md).

```
api.example.com
    proxy /v1/* -> app1:8080, app2:8080
        balance least-conn
        health /healthz every 5s
        strip_prefix /v1

upstream backend
    server 10.0.0.11:8080 weight 3
    server 10.0.0.12:8080
    server 10.0.0.13:8080 backup
    keepalive 64

example.com
    proxy -> backend
```

## Backends

A `proxy` line names its backends directly, or names an `upstream` whose
`server` lines list them. Settings in the `proxy` block win over the
upstream's. A target is `host:port`, or `http://` or `https://` with an
optional path; an `https` backend is reached over TLS with its certificate
verified. `h2c://` and `grpc://` backends speak HTTP/2 (see
[HTTP/2 and gRPC backends](#http2-and-grpc-backends)).

A `server` marked `down` is left out. One marked `backup` gets requests only
when every other backend is down.

A host name in a target is resolved by the system each time Allium opens a
connection to it, so a changed address is used as soon as the old
connections close.

### Service discovery

An upstream can find its backends in DNS instead of, or beside, `server`
lines:

```
upstream api
    discover srv _api._tcp.service.internal

upstream web
    discover dns web.internal 8080 every 10s
```

- `discover srv NAME` reads the SRV records of `NAME` (RFC 2782). Each
  record is a backend at its target and port, with the record's weight
  (from 1 to 1000). Only the records with the lowest priority take
  traffic; the others are backups.
- `discover dns NAME PORT` reads the A and AAAA records of `NAME`, and makes
  each address a backend on `PORT`, so requests are balanced over all of
  them rather than over the one address the system resolver gives first.

Both look again every 30 seconds (`every` changes it), and until the first
answer, every second. `scheme https` (or `h2c`, `grpc`, or an extension's
scheme) changes how the backends are reached; it is `http` by default.
`resolver ADDR` names the DNS server; by default it is the first
`nameserver` of `/etc/resolv.conf`, so Windows needs `resolver`.

A lookup that fails, or finds nothing, keeps the backends found last and
prints why, so a DNS outage doesn't take the upstream down. A reload keeps
them too. Discovered backends get passive health (`fail_after`) and circuit
breakers; `health` checks run only on `server` lines.

## Picking a backend

| `balance` | How the backend is picked |
|---|---|
| `round-robin` (default) | Smooth weighted round-robin: with weights 3 and 1, four requests go A, A, B, A |
| `least-conn` | The backend with the fewest requests in flight, relative to its weight |
| `least-time` | The backend that should answer soonest: its moving average time to a reply head, times the requests in flight to it plus one, relative to its weight. A backend with no answers yet is tried first |
| `random` | Two backends at random, then the one with fewer requests in flight |
| `first` | The first backend that is up, in the order written |
| `ip-hash` | Chosen by the client's address, so a client keeps its backend |
| `hash KEY` | Chosen by a placeholder value, such as `hash {cookie.session}` |
| `queue-depth` | The backend with the least work: what it last reported in its `load_header`, plus the requests in flight to it since, relative to its weight. With no reports it is `least-conn` |

The hash policies use rendezvous hashing: when a backend goes down, only the
clients that were on it move.

### Sticky sessions

`sticky cookie NAME [ttl DURATION]` sends each client back to the backend that
answered it first:

```
app.example.com
    proxy -> 10.0.0.1:8080, 10.0.0.2:8080
        sticky cookie srv ttl 12h
```

The first reply sets the cookie `NAME`, holding a short hash of the backend
(never its address), with `Path=/`, `HttpOnly`, `SameSite=Lax`, `Secure` over
HTTPS, and `Max-Age` when `ttl` is given (otherwise it lasts the browser
session). Later requests with that cookie go to the same backend while it is
up; if it is down or gone, the balancing policy picks another, and the reply
sets a new cookie.

### Mirroring

`mirror -> TARGET [percent N]` also sends a copy of each request to `TARGET`,
to try a new version with real traffic:

```
api.example.com
    proxy -> 10.0.0.1:8080
        mirror -> 10.0.0.9:8080 percent 10
```

The copy has the same method, path (after `strip_prefix` and `add_prefix`),
headers and body, plus `X-Allium-Mirror: 1`. It is sent in the background
once the request has been read; its reply is ignored, and a slow or failing
mirror never delays or changes the client's reply. Copies are dropped rather
than queued when more than 1,024 are waiting or 64 are being sent. A block
can have several `mirror` lines.

## Failures and retries

A backend fails a request when it can't be reached within `connect_timeout`
(5 seconds by default), closes the connection before replying, doesn't send
its reply head within `read_timeout` (60 seconds), or sends a malformed one.
The client then gets `502`, or `504` for a timeout.

The first two kinds are retried on another backend, up to `retries` more
times (one fewer than the number of backends by default), because the
backend never saw the request. A timeout or a malformed reply is not
retried: the backend may have acted on the request, and sending a `POST`
twice is worse than an error.

**Passive health:** a backend that fails `fail_after` requests in a row (3 by
default, or the `server` line's `max_fails`) is skipped for `fail_timeout`
(10 seconds), then tried again. One success clears its count.

**Active health:** `health PATH` starts a task per backend that requests
`PATH` every `every` (10 seconds), waiting up to `timeout` (5 seconds). A
backend is down while its replies are not `2xx` or `3xx` (or not `expect`,
when given), and up again at its first good reply. `health tcp` only opens
a connection (and closes it): the backend is up while connections succeed.
This is the check for stream blocks, and for backends with no health path.
`health grpc` asks a `grpc://` or `h2c://` backend's gRPC health service
(see [HTTP/2 and gRPC backends](#http2-and-grpc-backends)).

**Slow start:** with `slow_start DURATION`, a backend that comes back up
(after `fail_timeout`, or at its first good health check) starts with almost
no share of the requests and grows to its full weight over `DURATION`, so a
cold cache or a warming runtime isn't flooded. It applies to `round-robin`
and `least-conn`; backends up since Allium started get their full weight at
once.

**Retry budget:** `retry_budget PERCENT [min N]` lets retries add at most
`PERCENT` to the group's requests of the last 10 seconds (or the breaker's
`window`), plus `N` a second (3 by default). When most of a group is failing,
each request is then tried about once instead of once per backend, so the
retries don't add to the overload.

**Circuit breaker:** `breaker PERCENT [window D] [min N] [open D]` stops
sending requests to a group that is failing as a whole. Once `PERCENT` of
its requests in the last `window` (10 seconds) failed, counting both
requests no backend answered and `5xx` replies, and there were at least
`min` of them (20), the circuit opens: for `open` (30 seconds) every request
is answered `503` with a `Retry-After` header, and no backend is asked. Then
the counts start again.

```
/api/*
    proxy -> 10.0.0.5:8080, 10.0.0.6:8080
        retry_budget 20
        breaker 50 window 10s min 20 open 30s
```

Both work for `fastcgi`, `scgi` and `uwsgi` blocks too.

## Connections to backends

Connections are reused: after a complete reply the connection goes back to a
pool, which keeps up to `keepalive` idle connections per backend (32 by
default). A pooled connection that the backend has closed is replaced
without failing the request. A reload keeps the pool.

## The request sent

- The path, after `strip_prefix` and `add_prefix`, under the target's own
  path, with the query unchanged.
- The client's headers, without the hop-by-hop ones (`Connection`,
  `Keep-Alive`, `Transfer-Encoding`, `Upgrade` and the rest, and any named in
  `Connection`).
- `Host` as the client sent it, or the backend's own with `pass_host off`.
- `X-Forwarded-For` (the client's address appended to any it sent),
  `X-Forwarded-Proto` and `X-Forwarded-Host`.
- With `forwarded on`, the standard `Forwarded` header (RFC 7239) as well:
  `for=203.0.113.9;proto=https;host="example.com"` appended to any the
  client sent. An IPv6 address is written `for="[2001:db8::1]"`.
- The `header_up` edits: `header_up X-Real-IP {remote_ip}` sets a header,
  `header_up -Cookie` removes one.

The request body is read in full (up to `max_body`) before the backend is
contacted, and sent with a `Content-Length`, so a backend that fails can be
retried with it.

`stream_requests on` in the proxy block sends it on as it arrives instead,
for large uploads (nginx's `proxy_request_buffering off`):

```
/upload/*
    max_body 10gb
    proxy -> 10.0.0.5:8080
        stream_requests on
```

The body goes to the backend with the client's `Content-Length`, or chunked
when the client sent it chunked, and never sits whole in memory. `max_body`
still applies: a body that passes it is cut off with 413. Since the body
can be read only once, a backend that fails after it started is not retried
with another; a failed connect still is. Middleware on the route sees no
body. This applies to HTTP/1.1 clients; HTTP/2 clients' bodies are read
whole, and `h2c://` and `grpc://` backends get the body whole.

## The reply passed back

The backend's status and headers, without the hop-by-hop ones, then the
`header_down` edits. A reply up to 64 KiB is read whole; a longer one, or one
of unknown length, is streamed to the client as it arrives (chunked over
HTTP/1.1). A streamed reply can still be gzipped (see
[serving.md](serving.md#compression)).

## WebSocket

A WebSocket handshake (an HTTP/1.1 `GET` with `Connection: upgrade` and
`Upgrade: websocket`) is passed to the backend with those headers. When the
backend answers `101 Switching Protocols`, the client connection and the
backend connection become a tunnel: bytes go both ways unchanged until either
side closes, or nothing moves either way for `read_timeout` (one hour by
default for a tunnel). `websocket off` in a proxy block drops the upgrade
headers, so the backend sees a plain request.

Over plain HTTP each direction of a tunnel has a task of its own. When either
side uses TLS, one task takes turns reading both sides, waiting from 1 to
50 ms while nothing moves, which can add up to 50 ms to the first message
after a quiet spell. A tunnel is logged once it closes, with every byte sent
to the client. WebSockets over HTTP/2 (RFC 8441) are not offered yet.

## LLM backends

```
/v1/*
    tokens 200000/hour per key
    proxy -> gpu1:8000, gpu2:8000
        balance queue-depth
        load_header X-Queue-Depth
        generation_timeout 10m
        stream on
```

- **Streams pass straight through.** A reply of type `text/event-stream`,
  or any reply on a route with `stream on`, goes to the client piece by
  piece as it arrives, never read whole first, whatever its length.
- **`generation_timeout`** is how long a model may take: for its reply head
  (a non-streamed answer arrives only when it is done) and for the whole
  reply. `read_timeout` still bounds each gap in a stream, so a stalled
  stream is caught early while a long one runs on.
- **`balance queue-depth`** sends each request to the backend with the
  shortest queue, by the number each backend reports in `load_header` on
  its replies.
- **`tokens RATE per key|ip|header NAME`** limits tokens rather than
  requests. Each key has a bucket of `RATE` tokens that refills over the
  period. A request is let in while its bucket is above zero, and the
  tokens its reply reports are then taken out, so one large answer can hold
  the next requests back (`429` with `Retry-After`). Usage is read from the
  reply whatever the provider: OpenAI-style `usage` (`prompt_tokens`,
  `completion_tokens`, `total_tokens`, or the Responses API's
  `input_tokens` and `output_tokens`), Anthropic-style `usage` (`input_tokens`,
  `output_tokens`), at the top of the reply or under `message` or
  `response`, and in streamed events (Anthropic's `message_start` and
  `message_delta`, OpenAI's final usage chunk and `response.completed`).
  `per key` counts by `X-API-Key` or the bearer token, else the client's
  address. The buckets live in memory and are kept across reloads.

## MCP gateway

```
mcp.example.com
    auth keys /etc/allium/agent-keys
    limit 60/min per key
    mcp /tools -> 10.0.0.5:3000
        allow_tools search, read_file
        deny_tools delete_file
```

`mcp` proxies Model Context Protocol servers over Streamable HTTP, the
JSON-RPC transport where each message is a `POST` and replies come as JSON
or Server-Sent Events. It is a `proxy` in every other way (balancing, health
checks, retries, headers, streaming), and the middleware of its route
applies, so agents are authenticated, rate-limited and logged like any
client.

`allow_tools` and `deny_tools` limit the tools agents may use. A
`tools/call` for a tool not allowed never reaches the server: it is answered
with a JSON-RPC error (`-32602`, the code MCP uses for an unknown tool), and
in a batch one refused call refuses the batch. Every `tools/list` reply has
those tools taken out, in a JSON body or in each event of a stream, so
agents are not offered what they can't call.

## PROXY protocol

`proxy_protocol on` in a `proxy` block (or its upstream) starts every
backend connection with a PROXY protocol v1 line (`PROXY TCP4 CLIENT ALLIUM
CLIENT_PORT ALLIUM_PORT`), so a backend that reads it, such as HAProxy, a
mail server or another proxy, sees the client's address without trusting a
header. `proxy_protocol v2` sends the binary version 2 header instead
(TCP over IPv4 or IPv6), which most load balancers and mail servers also
read. Such a connection carries that one client's requests, so it is
never put back in the pool. Allium's own address is the `bind` address and
the port; with no `bind` it is `0.0.0.0`, until AIL can tell a connection's
local address ([kksimp/ail#2276](https://github.com/kksimp/ail/issues/2276)).
Stream blocks can also read it from their clients (below).

## Stream blocks (TCP and UDP)

```
stream :6432
    tls /etc/ssl/db.pem /etc/ssl/db.key
    allow 10.0.0.0/8
    max_connections 500
    idle_timeout 10m
    proxy -> db1:5432, db2:5432
        balance least-conn
        health tcp every 5s
```

A `stream` block proxies TCP connections, the way nginx's `stream` module
does: each connection is joined, byte for byte, to a connection to one
backend of its `proxy` line, picked by the balancing policy, with the next
backend tried when a connect fails. `tls CERT KEY` terminates TLS on the
way in (with `client_ca` in a `tls` block, clients must present
certificates). `allow` and `deny` close connections from other addresses,
`max_connections` closes connections over the limit, and `idle_timeout`
(10 minutes by default) closes a connection with no traffic either way.
`health tcp` in the `proxy` block checks each backend by opening a
connection, and the balancing policy skips backends that fail.

`proxy_protocol on` in the stream block reads a PROXY protocol header (v1
or v2) from each client, as sent by a load balancer in front, and uses its
address for `allow`, `deny` and balancing; in the `proxy` block it sends one
to the backend (version 2 with `proxy_protocol v2`). A stream with `tls` can't read one yet, since the TLS
handshake happens first. A stream listens on all addresses (or the `bind`
address) unless its address names a host. Changing stream blocks needs a
restart; a reload that changes them is refused.

### SNI passthrough

`sni HOSTS -> TARGETS` lines send TLS connections to backends by the server
name in the client's ClientHello, without decrypting them: the backend does
the TLS handshake with its own certificate, and Allium only reads the first
record to find the name.

```
stream :443
    sni app.example.com, www.example.com -> 10.0.0.1:443
    sni *.internal.example.com -> 10.0.0.2:443, 10.0.0.3:443
        balance least-conn
    proxy -> 10.0.0.9:443
```

An exact host wins over a wildcard, and a longer wildcard over a shorter one.
A connection whose name matches no `sni` line, or that sends no name, goes to
the block's `proxy` line, or is closed when there is none. Each `sni` line
takes the same options as `proxy` (balancing, health checks, PROXY protocol).
A stream with `sni` can't also terminate TLS with `tls`.

### UDP

`protocol udp` makes a stream relay datagrams instead, for DNS, syslog,
game servers, WireGuard and the like:

```
stream :53
    protocol udp
    allow 10.0.0.0/8
    idle_timeout 30s
    proxy -> 10.0.0.2:53, 10.0.0.3:53
```

Each client address is a session. Its first datagram picks a backend by the
balancing policy, and Allium opens a socket to it; later datagrams from that
client go to the same backend, and the backend's answers go back to the
client from the stream's address. Datagrams reaching a session's socket
from anywhere but its backend are dropped. A session ends after
`idle_timeout` (30 seconds by default) with no datagram either way.
`allow` and `deny` are checked when a session starts, and `max_connections`
caps the sessions open at once. Backend names are looked up when a session
starts. TLS, PROXY protocol and health checks are for TCP streams, and
`allium run` refuses them in a UDP stream.

## FastCGI (PHP-FPM)

```
blog.example.com
    root /var/www/blog
    try {path} {path}/ /index.php
    fastcgi -> 127.0.0.1:9000
        split .php
        param APP_ENV production
```

`fastcgi` sends requests to a FastCGI server such as PHP-FPM. It balances,
retries, marks servers down and reuses connections like `proxy` (FastCGI's
keep-connection flag), and streams the reply back as it arrives.

With `split .php`, the request path names a script under `root`:

| Request | What happens |
|---|---|
| `/info.php/extra?x=1` | runs `info.php`, with `PATH_INFO` `/extra` and `QUERY_STRING` `x=1` |
| `/` or `/blog/` | runs the directory's `index` file (`index.php` unless `index` says otherwise) |
| `/style.css` | a file that doesn't end in `.php` is served as a static file |
| `/nope.php` | a script that doesn't exist is answered `404` without asking PHP |
| `/.env`, `/.git/config` | hidden files are never run or served |

`try` picks the first path that exists, so the line above sends every
request that names no file to `/index.php`, the front controller of most PHP
frameworks; `REQUEST_URI` keeps the path the client asked for. Without
`split`, nothing is checked on disk and every request goes to the server as
it is, for FastCGI applications that are not script files.

The server gets the CGI/1.1 variables (`SCRIPT_FILENAME`, `SCRIPT_NAME`,
`PATH_INFO`, `QUERY_STRING`, `REQUEST_METHOD`, `REQUEST_URI`,
`DOCUMENT_ROOT`, `REMOTE_ADDR`, `REMOTE_USER`, `HTTPS` and the rest) and
every request header as `HTTP_*`, except `Proxy` (httpoxy) and names with an
underscore, which could pose as another header. `param NAME VALUE` sets or
replaces a variable; the value may use placeholders. The script's `Status`
header sets the status, and a `Location` with no `Status` is a `302`.
Lines the server writes to its error stream go to Allium's standard error.
A header sent more than once becomes one variable, its values joined with
`, ` (`; ` for `Cookie`).

## SCGI and uwsgi

```
app.example.com
    uwsgi -> 127.0.0.1:3031
        param APP_ENV production

legacy.example.com
    scgi -> 127.0.0.1:4000
```

`scgi` and `uwsgi` send requests to application servers that speak those
protocols, such as uWSGI (`socket = 127.0.0.1:3031`) or an SCGI server.
They take the same block as `fastcgi` (`root`, `split`, `index`, `param`)
and send the same variables, and they balance, retry and mark servers down
like `proxy`. Each request gets its own connection, since neither protocol
reuses one. The reply may be CGI headers (`Status:`) or, as uWSGI sends, a
full HTTP/1.1 head; either way it streams back as it arrives.

`allium import` converts nginx's `scgi_pass` and `uwsgi_pass` with their
`_param` and `_read_timeout` lines.

## HTTP/2 and gRPC backends

```
api.example.com
    /helloworld.Greeter/*
        proxy -> grpc://10.0.0.7:50051, grpc://10.0.0.8:50051
    /*
        proxy -> h2c://10.0.0.9:8080
```

An `h2c://` or `grpc://` backend gets the request over cleartext HTTP/2
with prior knowledge (RFC 9113 3.3); the two schemes mean the same thing.
The reply is passed on as it arrives, so server-streaming calls stream, and
the backend's trailers (`grpc-status`, `grpc-message` and any others) reach
clients that speak HTTP/2. Balancing, retries, breakers, `header_up` and
`header_down` work as for any backend. Clients reach gRPC routes over
HTTP/2: TLS with ALPN `h2`, or `http2 on` on a plain port.

Browsers can't make gRPC calls themselves, so gRPC-Web calls are translated
on the way, as Envoy does: a request with `Content-Type:
application/grpc-web` (or `+proto`, `+json`) over HTTP/1.1 or HTTP/2 goes to
a `grpc://` or `h2c://` backend as gRPC, and the reply comes back with its
trailers as the body's last frame. `application/grpc-web-text` (base64, for
clients that can't send binary) works the same way. No setting turns it on;
the content type decides. Pair it with `cors` when the page is on another
origin, with `expose grpc-status, grpc-message` so the page can read the status.

When Allium itself can't complete a gRPC or gRPC-Web call (no backend is up,
a connect fails, a breaker is open), it answers the way gRPC clients
understand: `200` with `grpc-status` 14 (UNAVAILABLE) and the HTTP status in
`grpc-message`, instead of an HTML error page.

- Each request opens its own backend connection; connections are not yet
  pooled or multiplexed.
- The request body is read whole before it is sent, so a bidirectional
  call whose client waits for a reply before it finishes sending does not
  work yet; unary, server-streaming and client-streaming calls do.
- `grpcs://` (gRPC over TLS) waits on ALPN in AIL's TLS client.
- Health checks to these backends speak HTTP/2: `health PATH` sends `GET
  PATH`, and `health grpc` calls the standard gRPC health service
  (`grpc.health.v1.Health/Check`), which must answer SERVING;
  `health grpc service NAME` asks about one service.

## Not built yet

`allium run` refuses these with the line that uses them: `tls_verify` (it
waits on TLS client options in AIL,
[kksimp/ail#2274](https://github.com/kksimp/ail/issues/2274)), and backends with a scheme other than `http`, `https`,
`h2c` or `grpc` (`unix:`, `grpcs://`, `ws://` and the like) that is not an
extension's protocol ([extensions.md](extensions.md#backend-protocols)). A FastCGI, SCGI or uwsgi server is
reached over TCP; Unix sockets wait on the AIL standard library
([kksimp/ail#2269](https://github.com/kksimp/ail/issues/2269)), so set
PHP-FPM's `listen` to `127.0.0.1:9000`.
