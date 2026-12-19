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
[HTTP/2 and gRPC backends](#http2-and-grpc-backends)), and `h3://` backends
HTTP/3 over QUIC (see [HTTP/3 backends](#http3-backends)).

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
The client then gets `502`, or `504` for a timeout, and the error log says
why: `allium: backend HOST:PORT: connect to HOST:PORT: ...`. Each backend logs
a reason once, until it answers again or fails for another reason, so a
backend that is down does not fill the log. When every backend of a group is
marked down, so none is tried, the log says `allium: proxy NAME: no backend
is up`, again once.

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

A backend may be a Unix socket: `server unix:/run/app.sock` in an upstream,
or `proxy -> unix:/run/app.sock`. Allium speaks HTTP/1.1 over it, sends
`Host` as the client gave it (or `localhost` with `pass_host off`), and
checks its health over the socket too. FastCGI, SCGI and uwsgi servers and
TCP stream backends may be Unix sockets the same way. For HTTP/2 (gRPC)
over a socket, as nginx's `grpc_pass` takes it, write
`grpc://unix:/run/app.sock` or `h2c://unix:/run/app.sock`. On Windows the
path starts with a drive instead: `unix:C:/allium/app.sock`.

A backend may be reached over TLS: `https://` speaks HTTP/1.1 and
`grpcs://` speaks HTTP/2 (gRPC) after agreeing on it by ALPN. The
certificate is checked against the system's trusted roots and the target's
host name. Four settings of the proxy or upstream block change that:

| Setting | Effect |
|---|---|
| `tls_verify off` | Accept any certificate. Use it only on a network you trust. |
| `tls_ca FILE` | Trust the PEM certificates in FILE instead of the system's roots (a private CA, or a backend's own self-signed certificate). |
| `tls_server_name NAME` | Send NAME by SNI and check the certificate against it, instead of the target's host. Useful when the target is an IP address. |
| `tls_client CERT KEY` | Present this certificate when the backend asks for one (mutual TLS). |

```
upstream billing
    server https://10.0.4.7:8443
    tls_ca /etc/allium/internal-ca.pem
    tls_server_name billing.internal
    tls_client /etc/allium/proxy.pem /etc/allium/proxy.key
```

The files are read when a connection is opened, so a renewed client
certificate is used without a reload. Health checks to a TLS backend use the
same settings. TLS 1.3 and TLS 1.2 are offered, with session resumption.

Connections are reused: after a complete reply the connection goes back to a
pool, which keeps up to `keepalive` idle connections per backend (32 by
default). Two proxies to the same TLS backend with different TLS settings
keep separate pools, so a connection opened with `tls_verify off` never
serves a proxy that checks certificates. A pooled connection that the backend has closed is replaced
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
- `Early-Data: 1` on a request answered from HTTP/3 early data, before
  the client's handshake was done (RFC 8470). A backend that answers
  `425 Too Early` gets the request again once the handshake is done; see
  [serving.md](serving.md#https-and-http2).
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
`header_down` edits. `Server` and `Date` are always Allium's own; the
backend's are not passed on, so a client never gets two. A reply up to 64 KiB is read whole; a longer one, or one
of unknown length, is streamed to the client as it arrives (chunked over
HTTP/1.1). A streamed reply can still be gzipped (see
[serving.md](serving.md#compression)).

### X-Accel-Redirect

An application can check a download's permissions and then let Allium send
the file: with `accel_redirect on` in the `proxy` (or `fastcgi`, `scgi`,
`uwsgi`) block, a reply carrying `X-Accel-Redirect: /path` is not sent.
Instead the request is routed again to that path, as a `GET` (a `HEAD` stays
a `HEAD`), or to a named route for `@name`. The backend's `Content-Type`,
`Content-Disposition`, `Cache-Control`, `Expires`, `Accept-Ranges` and
`Set-Cookie` go on the reply that replaces it, as nginx does. A path with
`..` segments gets `404`.

```
files.example.com
    proxy -> 127.0.0.1:3000
        accel_redirect on
    /protected/*
        internal on
        root /srv/uploads
        files
```

An `internal on` route answers only requests routed to it this way, or by
`try`; a client asking for `/protected/report.pdf` itself gets `404`.
`accel_redirect` is off by default, unlike nginx, so a backend can't make Allium serve another of
the site's paths unless the route asks for it. `allium import` turns it on
where nginx would use it: in the servers that have an `internal` location.

## WebSocket

A WebSocket handshake (an HTTP/1.1 `GET` with `Connection: upgrade` and
`Upgrade: websocket`) is passed to the backend with those headers. When the
backend answers `101 Switching Protocols`, the client connection and the
backend connection become a tunnel: bytes go both ways unchanged until either
side closes, or nothing moves either way for `read_timeout` (one hour by
default for a tunnel). `websocket off` in a proxy block drops the upgrade
headers, so the backend sees a plain request.

One task carries both directions of a tunnel, plain or TLS, and passes
bytes on as soon as they arrive. A tunnel is logged once it closes, with every byte sent
to the client.

### Over HTTP/2 and HTTP/3

Browsers that reach a site over HTTP/2 or HTTP/3 can open their WebSockets
on the same connection instead of a new HTTP/1.1 one. Allium announces
extended CONNECT on every HTTP/2 connection (RFC 8441) and on every HTTP/3
connection (RFC 9220), so a client sends `CONNECT` with `:protocol
websocket` on a stream of its own. Nothing needs configuring: such a request
goes through the same site, routes and middleware as the HTTP/1.1 handshake,
and the backend receives that handshake, a `GET` with `Upgrade: websocket`
and a fresh `Sec-WebSocket-Key`. Its `101` becomes a `200` on the client's
stream, and from then on the stream carries the WebSocket's frames both ways,
unchanged, under the same `read_timeout` and logging as an HTTP/1.1 tunnel.
A route that does not proxy answers `501`, as does a `:protocol` other than
`websocket`. Backends are reached over HTTP/1.1; an HTTP/2 backend refuses
WebSockets with `502`.

Each WebSocket is one stream, so the connection goes on serving the page's
other requests beside it. Over HTTP/2 the connection's task carries every
tunnel on the connection, waiting on the client and all their backends at
once; while it answers one of the connection's ordinary requests the
tunnels pause until that answer is under way. Over HTTP/3 the task that
owns the UDP socket carries them, and backend bytes reach the client on its
next turn, within 5 ms.

## LLM backends and the MCP gateway

```
/v1/*
    tokens 200000/hour per key
    proxy -> gpu1:8000, gpu2:8000
        balance queue-depth
        generation_timeout 10m

/mcp
    mcp -> 10.0.0.5:3000
        deny_tools delete_*
```

Model replies stream through unbuffered, `generation_timeout` bounds a whole
generation apart from `read_timeout`, and `balance queue-depth` picks the
backend with the shortest reported queue. `tokens` limits each API key by
the tokens its replies report, in every common provider's format. `mcp`
proxies Model Context Protocol servers, with tool allow and deny lists and
sessions kept on their server. All of it is described in [ai.md](ai.md).

## PROXY protocol

`proxy_protocol on` in a `proxy` block (or its upstream) starts every
backend connection with a PROXY protocol v1 line (`PROXY TCP4 CLIENT ALLIUM
CLIENT_PORT ALLIUM_PORT`), so a backend that reads it, such as HAProxy, a
mail server or another proxy, sees the client's address without trusting a
header. `proxy_protocol v2` sends the binary version 2 header instead
(TCP over IPv4 or IPv6), which most load balancers and mail servers also
read. Such a connection carries that one client's requests, so it is
never put back in the pool. Allium's own address in the header is the one
the client reached, even when Allium listens on every address.

Allium can also read the header from a load balancer in front of it.
`proxy_protocol on` in a site makes its port expect a PROXY protocol header
(version 1 or 2, whichever arrives) at the start of every connection, and
the address it names becomes the client's: `{remote_ip}`, the access log,
`allow` and `deny`, rate limits and the headers sent to backends all use
it. A connection that starts without a header is closed. The header comes
before the request names a site, so every site on that port must say
`proxy_protocol on`; `allium run` names the ones that don't. HTTP/1.1,
cleartext HTTP/2 (`http2 on`) and HTTPS all work this way:

```
:8080
    proxy_protocol on
    proxy -> 127.0.0.1:3000

example.com
    proxy_protocol on
    proxy -> 127.0.0.1:3000
```

On a TLS port the header arrives in clear text before the TLS handshake,
as a load balancer that passes TLS through sends it (AWS NLB, HAProxy
`send-proxy`, nginx `listen ... ssl proxy_protocol`), and the handshake
follows; HTTP/1.1 and HTTP/2 are both served after it. Turning
`proxy_protocol` on or off for a TLS port needs a restart; a reload that
changes it is refused. Stream blocks read the header from their clients too
(below).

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
to the backend (version 2 with `proxy_protocol v2`). In a stream with `tls`
the header comes first and the TLS handshake after it. A stream listens on all addresses (or the `bind`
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

`fastcgi` sends requests to a FastCGI server such as PHP-FPM, at
`host:port` or on a Unix socket (`fastcgi -> unix:/run/php/php-fpm.sock`). It balances,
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

- Connections are reused as for HTTP/1.1 backends: after a reply has been
  read to its end, the connection goes back to the pool (up to `keepalive`
  idle connections per backend) and carries the next request on its next
  stream. A connection carries one request at a time; requests are not yet
  multiplexed onto one connection. A pooled connection the backend has
  closed, or sent `GOAWAY` on, is replaced without failing the request.
- The request body is read whole before it is sent, so a bidirectional
  call whose client waits for a reply before it finishes sending does not
  work yet; unary, server-streaming and client-streaming calls do.
- `grpcs://` backends are gRPC over TLS, with the TLS settings of
  [Connections to backends](#connections-to-backends).
- Health checks to these backends speak HTTP/2: `health PATH` sends `GET
  PATH`, and `health grpc` calls the standard gRPC health service
  (`grpc.health.v1.Health/Check`), which must answer SERVING;
  `health grpc service NAME` asks about one service.

## HTTP/3 backends

```
upstream edge
    server h3://edge-1.internal
    server h3://edge-2.internal:8443
    tls_ca /etc/allium/internal-ca.pem
    health /healthz every 5s

app.example.com
    proxy -> edge
```

An `h3://` backend gets the request over HTTP/3 (RFC 9114) on QUIC (RFC
9000), on UDP port 443 unless the target names another. Clients reach Allium
over any protocol: a request that arrived over HTTP/1.1, HTTP/2 or HTTP/3
goes on to the backend the same way. Use it for backends that serve only
HTTP/3, or to keep QUIC's loss recovery on a lossy path between Allium and a
distant backend.

> **Known issue.** On the AIL commit Allium pins now, a backend that picks the
> TLS 1.3 suite `TLS_AES_256_GCM_SHA384` (most do, Allium and aioquic
> included) crashes Allium during the QUIC handshake. The fix is
> [kksimp/ail#2781](https://github.com/kksimp/ail/pull/2781); Allium moves to
> it once it lands in AIL.

- QUIC always runs TLS 1.3, and the backend's certificate is checked as for
  `https://`, with the same four settings (`tls_verify`, `tls_ca`,
  `tls_server_name`, `tls_client`; see
  [Connections to backends](#connections-to-backends)) and ALPN `h3`.
- The reply is passed on as it arrives, with the backend's trailers for
  clients that speak HTTP/2 or HTTP/3. Balancing, retries, breakers,
  `header_up`, `header_down` and `pass_host` work as for any backend.
- Connections are reused: after a reply has been read to its end, the
  connection goes back to the pool (up to `keepalive` idle connections per
  backend) and carries the next request on a new stream. A connection
  carries one request at a time. One near its idle timeout, or one the
  backend sent `GOAWAY` on, is not reused. A pooled connection that the
  backend no longer knows (it restarted) gets no answer at all; after a
  second, or four round trips if that is longer, the request goes on a new
  connection instead.
- A backend that answers with a Retry (RFC 9000 8.1.2) is followed once, as
  Allium's own `http3_retry on` does.
- The request body is read whole before it is sent, as for HTTP/2 backends.
  WebSocket requests are refused with `502`.
- `health PATH` checks open a new QUIC connection each time and send
  `GET PATH`; with `health tcp` a completed QUIC handshake is enough.
- Allium announces no QPACK dynamic table to the backend, so the backend's
  field sections use only the static table and literals (RFC 9204 3.2.3),
  and it accepts no server push.
- The address is IPv4: a host name is resolved to its first IPv4 address
  when a connection opens.

Not built yet: 0-RTT to backends, and several requests at once on one
connection.

`tests/h3/upstream.sh` tests the client against Allium's own HTTP/3 server
and against aioquic's, with Retry, large bodies both ways, trailers,
connection reuse, a backend that restarts, and health checks.

## Not built yet

`allium run` refuses backends with a scheme other than `http`, `https`,
`h2c`, `grpc`, `grpcs`, `h3` or `unix` (`ws://` and the like) that is not an
extension's protocol ([extensions.md](extensions.md#backend-protocols)).
