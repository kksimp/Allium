# AI gateway

Allium is also a gateway for AI traffic: model APIs, agent tool servers and
the crawlers that collect training data. Everything on this page is
provider-neutral. Replies are recognised by their shape, never by the name of
the backend, so a self-hosted model server and a hosted API are handled the
same way, and a new provider needs at most one more row in a table.

```
api.example.com
    /v1/*
        tokens 200000/hour per key
        cache
            semantic exact
            ttl 10m
        proxy -> gpu1:8000, gpu2:8000
            balance queue-depth
            generation_timeout 10m

tools.example.com
    auth keys /etc/allium/agent-keys
    limit 60/min per key
    mcp /mcp -> 10.0.0.5:3000, 10.0.0.6:3000
        deny_tools delete_*

example.com
    root /srv/site
    files
    crawlers block
        allow OAI-SearchBot, Claude-SearchBot
        robots on
```

The settings themselves are listed in [config.md](config.md#settings). The
proxy they build on is described in [proxy.md](proxy.md).

## Model backends

A model reply can take minutes and arrives a token at a time. Three things
make a proxy route fit for that.

**Streams pass straight through.** A reply of type `text/event-stream`
(Server-Sent Events), `application/x-ndjson` or `application/jsonl`, or any
reply on a route with `stream on`, goes to the client piece by piece as it
arrives, never read whole first. It carries `Cache-Control: no-cache`
(unless the backend set one) and `X-Accel-Buffering: no`, so a proxy or CDN
in front of Allium does not hold it back either. Event and JSON-lines streams
are never compressed; another reply on a `stream on` route may be gzipped,
flushed piece by piece.

**`generation_timeout`** bounds a whole generation. A model may think for
minutes before it sends its reply head, so on a route with
`generation_timeout` the head may take that long, and the whole reply must be
done within it. `read_timeout` (60 seconds by default) still bounds each gap
in a stream, so a stalled stream is caught early while a long one runs on. A
stream cut off by either timeout ends early; the client sees a truncated
body, since its status was already sent.

**`balance queue-depth`** sends each request to the backend with the shortest
queue. Model servers commonly report how many requests they are holding;
Allium reads that number from the `load_header` of each reply (`X-Queue-Depth`
when it is not named), as a whole number or as a fraction of capacity
(`0.7`). The estimate for a backend is its last report, moved by the change
in Allium's own requests in flight to it since then. A report older than 10
seconds is ignored, and the backend counts only Allium's requests in flight,
as with `least-conn`. With `health` checks on, each check reads the header
too, so an idle backend's report stays fresh. Backends with equal queues
share new requests at random, and weights divide the queue
(`server gpu3:8000 weight 2` takes twice the queue).

## Token quotas

```
/v1/*
    tokens 100000/min per key
    tokens 2000000/day per key
    proxy -> models:8000
```

`tokens RATE per key` limits the tokens each API key may use, counted from
what the model replies report, not from requests. A request is let in while
its key has used less than `RATE` over the last period; once the budget is
spent, the key gets `429 Too Many Requests` with `Retry-After` until enough
of it has aged out. Several `tokens` lines all apply.

| `per` | Who is counted |
|---|---|
| `key` | The API key: a bearer token in `Authorization`, else `X-API-Key`, `Api-Key` or `X-Goog-Api-Key`, else a `key` query parameter. A request with no key is counted by its client address, so leaving the key out does not escape the limit. |
| `ip` | The client address. |
| `header NAME` | The value of that header, such as a tenant id set by `auth forward`. |

Usage is counted over a sliding window: the tokens in the current period plus
the share of the previous period still inside the window, the estimate most
gateways use. A reply's tokens are counted when its body has passed, for a
stream at its end (or when the client leaves, with what was sent). A request
can therefore go over the budget by one reply's worth; the next one waits.
Replies carry `X-RateLimit-Limit-Tokens` and `X-RateLimit-Remaining-Tokens`,
the budget left before this reply's own tokens.

The counts live in memory and are kept across reloads. Identical `tokens`
lines in one site share one budget per key, so a key's tokens on `/v1/chat`
and `/v1/embeddings` can be limited together.

### How usage is read

Each reply is read as it passes, without slowing it down: a JSON body whole,
an event stream event by event, and a JSON-lines stream line by line. Only
events and lines that can hold a count are parsed. The first shape that fits
gives the count, and in a stream the largest counts seen win, since streams
repeat running totals.

| Where | Input tokens | Output tokens | Used by |
|---|---|---|---|
| `usage` | `prompt_tokens` | `completion_tokens` | Chat Completions-style APIs, most open-source model servers; streamed in the last chunk |
| `usage`, `message.usage`, `response.usage` | `input_tokens` + `cache_creation_input_tokens` + `cache_read_input_tokens` | `output_tokens` | Messages-style and Responses-style APIs; streamed in `message_start` and `message_delta`, or `response.completed` |
| `usageMetadata` | `promptTokenCount` | `candidatesTokenCount` + `thoughtsTokenCount` | APIs that report `usageMetadata`, in every streamed chunk |
| `usage`, `metadata.usage` | `inputTokens` | `outputTokens` | Camel-case APIs; streamed in a `metadata` event |
| `usage.tokens` | `input_tokens` | `output_tokens` | APIs that report billed units beside the tokens |
| top level | `prompt_eval_count` | `eval_count` | Local model servers, in the final line |
| `details` | `prompt_tokens` | `generated_tokens` | Text-generation servers |

Cached prompt tokens that a provider reports apart from its input count are
added to the input, so every provider counts every prompt token once. The
table is `SHAPES` in `ai/usage.ail`; a new provider is one more row.

On a route with `tokens`, the JSON access log of each reply that reported
usage has `tokens_in` and `tokens_out`.

## Semantic cache

```
/v1/*
    cache
        semantic exact
        ttl 10m
        size 256mb
    proxy -> models:8000
```

A `cache` block with `semantic` caches model replies. A request that has been
answered before is answered from memory: no backend call, no wait, and no
tokens counted against its key.

**`semantic exact`** (the default mode) matches a request by its normalised
body. The JSON is read, its members sorted at every level, surrounding
spaces trimmed from its strings, and the members that differ per request
without changing the answer dropped (`user`, `metadata`, `request_id`,
`stream_options`, `service_tier`, `store`). Two requests that differ only in
layout or member order share an entry. `stream` is kept, so a streamed and a
whole request are cached apart.

**`semantic similar`** also answers a request whose text means nearly the
same as a cached one. The texts of the request (its `content`, `text`,
`prompt`, `input`, `system` and `instructions` members) are sent to the
`embeddings` endpoint the operator names, and the reply's vector is compared
by cosine with those of cached requests whose other members are identical
(the same model, temperature, tools and so on). The closest at or above
`threshold` (0.95 by default) is the answer.

```
cache
    semantic similar
    embeddings http://embedder:8080/v1/embeddings model small-embed
    threshold 0.92
```

The endpoint is sent `{"input": TEXT}`, with `model` when the line names one,
and every common reply shape is read: `data[0].embedding`, `embedding`,
`embedding.values` and `embeddings[0]`. It is called once for each request
that misses the exact match, with a 5-second limit; when it fails, the
request goes to the backend as a miss. No embeddings are made by Allium
itself, and nothing is sent anywhere the configuration does not name.

What is cached, and for whom:

- By default each API key has its own entries, so one tenant never sees an
  answer to another's prompt. `key` replaces that scope with placeholders:
  `key {host}{path}` shares entries between all keys, and
  `key {host}{path}{header.X-Tenant}` shares them within a tenant.
- Only `POST` requests are looked up, unless `methods` lists more, and only
  `200` replies are stored. A request with `Cache-Control: no-cache` or
  `no-store` skips the cache, and a reply with `no-store` or `private` is not
  stored.
- A streamed reply is copied as it passes and stored once complete; a hit
  replays it whole. Entries last `ttl` (one hour by default). A reply larger
  than 1/256 of `size` (256 KiB at the default size) is not stored.
- Replies say `X-Cache: MISS`, `X-Cache: HIT` (with `Age`) or
  `X-Cache: HIT; similar`.

The cache lives in memory and is kept across reloads. Its budget is the
largest `size` among the semantic cache blocks (64 MiB by default), shared
by all of them; the least recently used entries are dropped first. A
`cache` block without `semantic` is the HTTP cache of
[serving.md](serving.md#caching).

## MCP gateway

```
tools.example.com
    auth keys /etc/allium/agent-keys
    limit 60/min per key
    log /var/log/allium/tools.log format json
    mcp /mcp -> 10.0.0.5:3000, 10.0.0.6:3000
        allow_tools search, read_*
        deny_tools read_secrets
```

`mcp` proxies Model Context Protocol servers, over both of the protocol's
HTTP transports: Streamable HTTP (each message a `POST`, answered with JSON
or an event stream, with `GET` for the server's own stream) and the older
SSE transport (a `GET` event stream that names the URL to post messages to).
In every other way it is a `proxy`: balancing, health checks, retries,
timeouts and header edits all apply, and so does the middleware of its
route. Agents are authenticated (`auth`), rate-limited (`limit`, `tokens`)
and logged like any other client.

**Tool rules.** `allow_tools` and `deny_tools` take tool names, or prefixes
ending in `*`. With `allow_tools`, only the tools it lists may be called;
`deny_tools` wins over it. A `tools/call` for a tool ruled out never reaches
the server: Allium answers it with a JSON-RPC error (`-32602`, the code MCP
uses for an unknown tool), and one such call in a batch refuses the batch.
Every `tools/list` answer has those tools taken out, whether it comes as JSON
or as events, so agents are not offered tools they can't call.

**Sessions.** A session stays on the server that started it. Allium notes
the `Mcp-Session-Id` each server gives out, and sends later requests with
that id to the same server; for the SSE transport it reads the session from
the message URL in the stream's `endpoint` event. If that server is no longer
among the backends, the request is balanced as usual.

**Paths.** With `strip_prefix`, the SSE transport's `endpoint` event gets the
prefix back, so clients post their messages through the gateway.

**Streams.** An MCP event stream may stay quiet for a long time between
events, so `mcp` routes wait up to an hour for the next piece unless
`read_timeout` says otherwise.

The JSON access log names the method of each message (`mcp_method`), the
tool it calls (`mcp_tool`), and a tool refused by the gateway
(`mcp_denied`):

```json
{"time":"2026-12-04T09:41:07.102Z","method":"POST","uri":"/mcp","status":200,"upstream":"10.0.0.5:3000","mcp_method":"tools/call","mcp_tool":"search", ...}
```

## AI crawlers

```
example.com
    crawlers block
        allow OAI-SearchBot, Claude-SearchBot
        pay CCBot
        price "USD 0.01"
        ranges /etc/allium/crawler-ranges.txt
        robots on
        llms_txt /srv/site/llms.txt
```

Allium knows the user-agent tokens that AI crawlers and agents publish, from
more than twenty operators (the list is `CRAWLERS` in `ai/crawlers.ail`).
The value after `crawlers` is what they all get by default; `allow`, `block`
and `pay` set it for crawlers by name (`*` for all). A blocked crawler gets
`403`. One that must pay gets `402 Payment Required`, with the `price` in a
`crawler-price` header. Other clients are not affected.

**Address ranges.** A user agent can be forged. Crawler operators publish
the addresses their crawlers use; `ranges FILE` names a file of them, one
crawler per line, with its CIDR ranges:

```
# crawler-ranges.txt (example addresses): refreshed by a daily job from
# each operator's published list
GPTBot 192.0.2.0/28, 192.0.2.16/28
ClaudeBot 198.51.100.0/24
```

A request that names a crawler listed there but comes from elsewhere is an
impostor and gets `403`, whatever the rules say for the crawler it claims to
be. Crawlers the file doesn't list are judged by their user agent alone.
Allium reads the file again a minute after it last did, so a job that
refreshes it needs no reload; Allium itself never fetches the lists.

**robots.txt and llms.txt.** `robots on` serves a generated `/robots.txt`
that disallows every crawler that is blocked or must pay, so well-behaved
crawlers stop before they are refused. `llms_txt FILE` serves that file as
`/llms.txt` ([llmstxt.org](https://llmstxt.org)), as Markdown.

## Testing without a model

`tests/e2e/model.ail` is a mock model and tool server: it answers in the
Chat Completions, Messages and JSON-lines styles, streams tokens with a set
delay, makes embeddings from the words of its input, reports
`X-Queue-Depth`, and serves MCP over both transports. `tests/e2e/ai.sh`
runs every feature on this page against it, and the AI rows of the
benchmark use it too. No test or benchmark ever calls a real model API.

## Not built yet

- `allium explain` and `allium suggest`, the offline configuration assistant
  (milestone M9).
- The agent-safe admin API with dry runs and rollback (milestone M7).
- Request coalescing for the semantic cache: concurrent identical requests
  that miss each go to the backend.
- A metrics endpoint for model backends' load (`load_header` reads replies
  and health checks only).
