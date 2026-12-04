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

## Not built yet

`allium run` refuses these with the line that uses them: `tls_verify`,
`proxy_protocol`, and backends with a scheme other than `http` or `https`
(`unix:`, `h2c://`, `grpc://`, `ws://` and the like). Request bodies are not
yet streamed to the backend.
