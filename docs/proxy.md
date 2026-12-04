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
verified.

A `server` marked `down` is left out. One marked `backup` gets requests only
when every other backend is down.

## Picking a backend

| `balance` | How the backend is picked |
|---|---|
| `round-robin` (default) | Smooth weighted round-robin: with weights 3 and 1, four requests go A, A, B, A |
| `least-conn` | The backend with the fewest requests in flight, relative to its weight |
| `random` | Two backends at random, then the one with fewer requests in flight |
| `first` | The first backend that is up, in the order written |
| `ip-hash` | Chosen by the client's address, so a client keeps its backend |
| `hash KEY` | Chosen by a placeholder value, such as `hash {cookie.session}` |
| `queue-depth` | The backend with the least work: what it last reported in its `load_header`, plus the requests in flight to it since, relative to its weight. With no reports it is `least-conn` |

The hash policies use rendezvous hashing: when a backend goes down, only the
clients that were on it move.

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
when given), and up again at its first good reply.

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
- The `header_up` edits: `header_up X-Real-IP {remote_ip}` sets a header,
  `header_up -Cookie` removes one.

The request body is read in full (up to `max_body`) before the backend is
contacted, and sent with a `Content-Length`.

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
header. Such a connection carries that one client's requests, so it is
never put back in the pool. Allium's own address is the `bind` address and
the port; with no `bind` it is `0.0.0.0`, until AIL can tell a connection's
local address ([kksimp/ail#2276](https://github.com/kksimp/ail/issues/2276)).
Stream blocks can also read it from their clients (below).

## Stream blocks (TCP)

```
stream :6432
    tls /etc/ssl/db.pem /etc/ssl/db.key
    allow 10.0.0.0/8
    max_connections 500
    idle_timeout 10m
    proxy -> db1:5432, db2:5432
        balance least-conn
```

A `stream` block proxies TCP connections, the way nginx's `stream` module
does: each connection is joined, byte for byte, to a connection to one
backend of its `proxy` line, picked by the balancing policy, with the next
backend tried when a connect fails. `tls CERT KEY` terminates TLS on the
way in (with `client_ca` in a `tls` block, clients must present
certificates). `allow` and `deny` close connections from other addresses,
`max_connections` closes connections over the limit, and `idle_timeout`
(10 minutes by default) closes a connection with no traffic either way.

`proxy_protocol on` in the stream block reads a PROXY protocol header (v1
or v2) from each client, as sent by a load balancer in front, and uses its
address for `allow`, `deny` and balancing; in the `proxy` block it sends one
to the backend. A stream with `tls` can't read one yet, since the TLS
handshake happens first. A stream listens on all addresses (or the `bind`
address) unless its address names a host. Changing stream blocks needs a
restart; a reload that changes them is refused.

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

## Not built yet

`allium run` refuses these with the line that uses them: `tls_verify` (it
waits on TLS client options in AIL,
[kksimp/ail#2274](https://github.com/kksimp/ail/issues/2274)), and backends with a scheme other than `http` or `https`
(`unix:`, `h2c://`, `grpc://`, `ws://` and the like). A FastCGI server is
reached over TCP; Unix sockets wait on the AIL standard library
([kksimp/ail#2269](https://github.com/kksimp/ail/issues/2269)), so set
PHP-FPM's `listen` to `127.0.0.1:9000`. Request bodies are not
yet streamed to the backend.
