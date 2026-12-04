# Reverse proxy

`proxy` sends a request to one of a group of backends and passes the reply
back to the client. This page describes what the proxy does today: picking a
backend, retries, health checks, connection reuse and the headers it sends.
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

## Not built yet

`allium run` refuses these with the line that uses them: `stream`, `tls_verify`, `load_header`, `proxy_protocol`,
`generation_timeout`, the `queue-depth` policy, and backends with a scheme
other than `http` or `https` (`unix:`, `h2c://`, `grpc://`, `ws://` and the
like). Request bodies are not yet streamed to the backend.
