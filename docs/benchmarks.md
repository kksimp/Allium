# Benchmarks

Allium v1 ships only when it matches or beats the fastest existing tool on
every row of the benchmark table, on Linux x86-64 ([v1 spec, section
7](v1-spec.md#7-performance-gate)). This page explains how the comparison is
run and where the numbers are. "Matches" means Allium's median is within the
measured run-to-run spread of the best tool's median, and never more than 2%
worse.

## Latest results

The first baseline of the compared tools, measured 2026-12-04 on Evas-PC (Ryzen
9 5900X, Windows 11, WSL2 Ubuntu 24.04): server on cores 0-3, origin on 4-7,
load on 8-23, 5 runs of 30 s after a 5 s warm-up, no errors. Medians, best
first; the [full summary](../bench/results/2026-12-04-evas-gate-baseline/summary.md)
has the spread and p99 of each, and the raw output is beside it. Allium was
not in this run; it now has a setup for every row in the harness
([`bench/tools/allium/`](../bench/tools/allium/)), and its numbers join this
table from the next run.

| Row | Workload | Results |
|---|---|---|
| 1 | 1 KB static file | H2O 84,902 · nginx 73,921 · OpenLiteSpeed 69,839 · Caddy 26,919 req/s |
| 2 | 100 MB static file | OpenLiteSpeed 23,808 · nginx 19,046 · H2O 11,151 MB/s |
| 3 | Reverse proxy | HAProxy 45,879 · nginx 32,014 · Envoy 17,041 · Traefik 15,139 · Caddy 10,578 req/s |
| 4 | New TLS 1.3 connections | H2O 7,242 · nginx 4,769 · HAProxy 3,712 handshakes/s |
| 5 | HTTP/2 over TLS | H2O 608,807 · nginx 260,501 · HAProxy 225,763 · Envoy 168,853 req/s |
| 9 | Proxy cache hit | nginx 86,238 · Varnish 58,683 req/s |
| 10 | On-the-fly gzip | Caddy 3,505 · nginx 1,500 · H2O 1,402 req/s |
| 11 | Least-connections balancing | HAProxy 53,043 · nginx 49,144 · Envoy 29,899 req/s |

These numbers show which tool Allium must beat on each row, but they are too
noisy to decide a close result: the spread between runs was 10 to 28% on most
rows, and up to 55%. WSL2 adds kernel time and jitter, and this run predates
the harness recording core use, so a load-capped row could not be detected.
The gate run brings the noise down with more runs on a quiet host (see [The
gate run](#the-gate-run)).

### HTTP/3 row, first measurement (cloud check, 2026-12-13)

Row 8 joined the harness: h2load built with HTTP/3, 64 connections of 100
streams each, the 1 KB file, on the cloud host of the checks below (server on
cores 0-1, load on 2-3), 3 runs of 10 s, no errors ([summary and raw
output](../bench/results/2026-12-13-cloud-h3/summary.md)). The servers' configurations
are in `bench/tools/*/quic.conf` and `bench/tools/caddy/quic.Caddyfile`.

| Tool | Requests/s | p99 |
|---|---:|---:|
| H2O | 376,338 | 20.7 ms |
| nginx | 352,153 | 21.9 ms |
| Caddy | 23,224 | 545 ms |
| Allium | 3,931 | 7.3 s |

Allium's number was falling from run to run, and measuring it found five
costs, four of them now gone from Allium:

- **Streams were never forgotten.** A connection kept every request stream it
  ever had, and each packet it sent walked all of them, copying each one. A
  stream is now dropped once its reply is sent and its request read; a late
  copy of a packet on it is ignored.
- **Packets copied loss-recovery state.** Building a packet copied each
  packet-number space, with its list of packets in flight. It is now read in
  place.
- **Answered requests were kept.** The HTTP/3 loop held every answered
  request of a connection until the connection closed. They are now dropped
  with their streams.
- **Every connection ran for every datagram.** After each datagram the loop
  ran the timers and sending of every connection. Now a datagram or a reply
  runs only its own connection, and all of them run every millisecond for
  their timers.
- **Request tasks were kept (AIL).** A `TaskGroup` keeps every task added to
  it until `wait_all`, and grows its list a few slots at a time, so a
  listener's group held a task record for every request it ever answered:
  about 5 KB a request, and the cause of the falling numbers. This and two
  smaller AIL costs (the HPACK Huffman tree, rebuilt for every header string
  QPACK decodes, and bytes literals that allocate on each evaluation) are
  fixed in [kksimp/ail#2636](https://github.com/kksimp/ail/pull/2636).

On AIL seed 2026.12.12a, Allium now answers about 5,300 requests/s at 260 µs
of CPU per request, still losing memory with every request until #2636 lands.
Built with #2636 it answers about 16,000 requests/s at 90 µs per request, and
its memory stays flat over repeated runs. The next cost is AES key setup:
AIL expands the packet-protection keys for every packet it seals or opens
([kksimp/ail#2643](https://github.com/kksimp/ail/issues/2643)), about a
tenth of each request. nginx and H2O spend 4 to 5 µs of CPU per request on this
row.

### Proxy rows on AIL seed 2026.12.12a (cloud check, 2026-12-13)

The same host and setup as the check below, with Allium's own proxy path
made cheaper: the reply head from a backend is read in one pass, with no
list of lines and no allocation for the header names backends usually send;
the group of backends a `proxy` setting names is made once per
configuration instead of once per request; and a reply is no longer copied
to add a sticky-session cookie or a cache status.

| Row | Workload | Before | After | CPU per request |
|---|---|---:|---:|---|
| 3 | Reverse proxy | 22,500 | 28,800 req/s | 82 → 66 µs |
| 9 | Proxy cache hit | 55,000 | 55,000 req/s | 34 µs, unchanged |
| 11 | Least-connections balancing | 20,500 | 25,800 req/s | 90 → 72 µs |

HTTP/3 requests no longer copy the configuration. Each request copied it
twice (once to find the route's body limit when its headers arrived, once
to answer it) and built a context of its own, a third copy of the route
plan. Now the HTTP/3 loop copies the configuration once, and again after a
reload, and requests read it and the port's shared context in place, as
HTTP/1.1 and HTTP/2 requests do.

What remains is mostly the AIL runtime. Garbage collection takes about a
fifth of the proxy row's CPU (with a heap goal of 256 MB, `AIL_GC_GOAL_MB`,
the same build needs 18% less CPU per request), each wait for a socket
allocates and copies a buffer for the waiting task's stack, and the kernel's
loopback sends take about 15%. A cache hit spends most of its time reading
the request and writing the reply, which every row shares.

### Allium against nginx on AIL seed 2026.12.10a (cloud check, 2026-12-12)

A development check in a 4-core cloud container (Xeon at 2.1 GHz): server on
cores 0-1, origin on 2, load on 3, 3 runs of 10 s after a 3 s warm-up, no
errors. nginx is load-capped on most rows here (one load core can't saturate
it), so its real lead is larger than these numbers show. Run-to-run noise on
this host is about 10%, so changes were also checked by server CPU time per
request. The summaries before and after the changes below are in
[`bench/results/2026-12-12-cloud-1210a/`](../bench/results/2026-12-12-cloud-1210a/after/summary.md).

| Row | Workload | nginx | Allium |
|---|---|---:|---:|
| 1 | 1 KB static file | 127,822 | 49,938 req/s |
| 3 | Reverse proxy | 120,593 | 21,595 req/s |
| 5 | HTTP/2 over TLS | 223,646 | 2,302 req/s |
| 9 | Proxy cache hit | 130,876 | 49,461 req/s |
| 10 | On-the-fly gzip | 613 | 24,874 req/s (leads) |
| 11 | Least-connections balancing | 120,080 | 18,403 req/s |

Allium leads row 10 because it compresses a static file once and keeps the
result (see [Compression](serving.md#compression)); nginx compresses it for
every request. On the other rows most of Allium's time goes to the AIL
runtime rather than to Allium's own code: the allocator's lock, garbage
collection and task switches
([kksimp/ail#2428](https://github.com/kksimp/ail/issues/2428)). Row 5 is the
furthest behind: Allium answers each HTTP/2 stream in a task of its own, and
each wait on a channel between that task and the connection's costs a thread
wake and the task pool's lock
([kksimp/ail#2560](https://github.com/kksimp/ail/issues/2560)). With streams
answered in order on one task, the same server does about 32,000 req/s, but
then a large download holds up the other requests on its connection.

Changes from this check: an HTTP/2 connection copies the configuration once
instead of once per stream (row 5, 1,700 to 2,300 req/s); small static files
are kept whole by the open-file cache, so a request for one costs two system
calls instead of seven (row 1, about 10% less CPU per request); and the
request counters behind `/metrics` no longer share one lock.

### Allium against nginx on AIL seed 2026.12.12a (cloud check, 2026-12-13)

The same setup as the check above, on AIL seed 2026.12.12a. Raw output is in
[`bench/results/2026-12-13-cloud-1212a/`](../bench/results/2026-12-13-cloud-1212a/before/summary.md).

| Row | Workload | nginx | Allium |
|---|---|---:|---:|
| 1 | 1 KB static file | 142,871 | 59,542 req/s |
| 2 | 100 MB static file | 1,812 | 1,720 req/s (both load-capped) |
| 3 | Reverse proxy | 117,705 | 25,381 req/s |
| 4 | New TLS 1.3 connections | 1,826 | 2,116 handshakes/s (both load-capped; Allium used 86% of its cores, nginx 42%) |
| 5 | HTTP/2 over TLS | 233,916 | 4,506 req/s |
| 9 | Proxy cache hit | 138,993 | 54,759 req/s |
| 11 | Least-connections balancing | 118,640 | 22,684 req/s |

On one core a static request costs Allium about 29 µs of CPU and nginx
under 8.5 µs. No single cost explains the gap: about 16 KB is allocated per
request (garbage collection is about 13% of the time), and the rest is
spread over reading, parsing, the file lookup and the reply.

The first round of changes to the HTTP/1.1 path took row 1 to 71,167 req/s
and row 10 to 30,916 req/s ([after](../bench/results/2026-12-13-cloud-1212a/after/summary.md)),
about 15% less CPU per request. The `Date` header is made once a second per
connection; the reply head is built as one string; the request head is
parsed where it lies, not line by line; a request adds one count to the
latency histogram instead of one per bucket; a static file costs one
open-file cache lookup instead of two; and a request no longer copies the
open-file cache's locks or, unless it is an error, its reply.

The second round took row 1 to 76,183 req/s
([batch 2](../bench/results/2026-12-13-cloud-1212a/batch2/summary.md)), about
13% less CPU per request again. Each port's request context is now made once
per configuration and read in place by every HTTP/1.1 connection and HTTP/2
stream, where before each connection built its own copy of the routing plan
and the shared caches; and a cached small file keeps its `Last-Modified`
value. Row 5 stays at about 4,400 req/s until
[kksimp/ail#2560](https://github.com/kksimp/ail/issues/2560) is fixed.

The third round took row 1 to 84,805 req/s
([batch 3](../bench/results/2026-12-13-cloud-1212a/batch3/summary.md)): a
path that is already normal (no escapes, no empty, `.` or `..` segments) is
used as it is, the request's headers are read in one pass for `Host` and
framing, and each route's `files` options are built once per configuration
instead of for every request.

### Proxy, HTTP/2 and HTTP/3 rows on AIL seed 2026.12.13a (cloud check, 2026-12-19)

Allium at `af72776` (AIL main `80078fc9`, seed 2026.12.13a) against nginx, on
the same 4-core cloud host as the other cloud checks on this page: server on
cores 0-1, origin on 2, load on 3 for the proxy rows and on 2-3 for the
others, 3 runs of 10 s after a 3 s warm-up, no errors ([summary](../bench/results/2026-12-19-cloud-main-af72776/summary.md)).
Medians in requests per second. Where nginx is load-capped, the load generator
set its number, so Allium's real share is lower still.

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 3 | Reverse proxy | 113,913 | 46,978 | 41% |
| 5 | HTTP/2 over TLS | 310,364 | 15,076 | 5% |
| 8 | HTTP/3 over QUIC | 295,668 | 30,261 | 10% |
| 9 | Proxy cache hit | 155,372 (load-capped) | 93,927 | 60% or less |
| 11 | Least-connections balancing | 132,252 (load-capped) | 41,850 | 32% or less |

Since the proxy rows were measured on seed 2026.12.12a (above), rows 3 and 11
are about 1.6 times faster and row 9 about 1.7 times. Most of that came from
the AIL runtime: an AIL mutex now wakes one waiter instead of all of them, a
waiting task's stack buffer is reused, and `allium run` sets a 128 MB heap
goal. In Allium, backend connection counts are atomics instead of a lock, so a
proxied request no longer takes the statistics lock. HTTP/3 requests no longer
copy a stream to write to it, QPACK finds a static-table entry by name with
one map lookup, and the loss timers look at one packet instead of the whole
list of packets in flight: about 5% less CPU per request.

What remains on rows 3, 9 and 11 is spread thin. On the proxy row the kernel
takes about half of the CPU (mostly loopback sends and the wake-ups they
cause), the AIL runtime about a third and Allium's own code about 15%.

HTTP/2 kept every stream's two tasks in memory until the server stopped: a
finished task taken off AIL's run queue still pointed at the next one, so one
task waiting on a socket kept every later task alive. After 200,000 requests
the server held 1.27 GB. The fix is in AIL
([kksimp/ail#2786](https://github.com/kksimp/ail/pull/2786)): with it the
server holds 323 MB and, with that PR's other change, spends about 7% less
CPU per request. The same PR seals TLS records in place and lets a handler's
small write go without waiting for the connection's task: together they cut
the HTTP/2 row's server CPU per request by about a third (123-138 µs to 85-94
µs on this host). Allium pins an AIL commit with them since 2026-12-19.

### One core on AIL seed 2026.12.13a (cloud check, 2026-12-19)

The same Allium source built with AIL seed 2026.12.12a and with 2026.12.13a,
one server core (`workers 1`), the 1 KB file, three alternating 6-second runs
each ([raw output](../bench/results/2026-12-19-cloud-1213a/README.md)). CPU is
the server's own, per request.

| Workload | 12.12a | 12.13a |
|---|---:|---:|
| HTTP/1.1, keep-alive (256 connections) | 50,500 req/s, 19 µs | 53,400 req/s, 18 µs |
| HTTP/1.1, `Connection: close` | 10,900 req/s, 91 µs, 2-2.8 GB peak | 21,100 req/s, 46 µs, 280 MB peak |
| New TLS 1.3 connection per request | 1,820 req/s, 544 µs, 890 MB peak | 3,940 req/s, 250 µs, 140-160 MB peak |

The new seed halves the cost of a new connection. A closed connection no
longer leaves memory behind in the runtime, and the TLS handshake uses the
CPU's AES instructions, keeps HMAC pad states per secret, hashes the
transcript as it grows and computes X25519 in 51-bit limbs. Keep-alive
requests are about 5% cheaper. With the 128 MB heap goal that `allium run`
sets, peak memory stays between 130 and 160 MB in these runs.

### Plain HTTP and TLS on AIL main 2a9be56c (cloud check, 2026-12-26)

For each file sent over TLS, AIL read the file into new memory and encrypted it into more
new memory, which is not in the processor's cache. AIL main 2a9be56c keeps two buffers per
worker thread and uses them again ([kksimp/ail#3220](https://github.com/kksimp/ail/pull/3220)).
Requests per second, medians of 8 rounds in turn on one 4-core cloud host with AES-NI and
VAES ([all runs](../bench/results/2026-12-26-cloud-2a9be56c/README.md)); "Before" is Allium
on AIL main c914473b:

| Server cores and file | nginx | Before | Now | Now, of nginx | CPU per request (lower in) |
|---|---:|---:|---:|---:|---:|
| Plain, one core, 1 KB | 98,536 | 107,594 | 104,528 | 106% | -2% (4 of 8) |
| Plain, one core, 1 KB, new connection per request | 53,572 | 50,579 | 50,038 | 93% | +0% (3 of 8) |
| Plain, one core, 16 KB | 97,608 | 91,482 | 96,742 | 99% | -11% (6 of 8) |
| Plain, one core, 100 KB | 45,850 | 50,912 | 53,644 | 117% | -6% (6 of 8) |
| Plain, two cores, 1 KB | 233,069 | 232,773 | 235,289 | 101% | -1% (5 of 8) |
| Plain, two cores, 100 KB | 110,766 | 104,701 | 105,064 | 95% | +1% (2 of 8) |
| TLS, one core, 1 KB | 72,804 | 83,142 | 87,417 | 120% | -6% (6 of 8) |
| TLS, one core, 1 KB, new connection per request | 5,070 | 6,106 | 5,916 | 117% | +4% (3 of 8) |
| TLS, one core, 16 KB | 57,857 | 59,659 | 71,356 | 123% | -16% (7 of 8) |
| TLS, one core, 100 KB | 15,944 | 13,220 | 21,230 | 133% | -39% (8 of 8) |
| TLS, one core, 1 MB | 1,666 | 1,722 | 2,264 | 136% | -24% (8 of 8) |
| TLS, two cores, 1 KB | 183,872 | 209,193 | 205,196 | 112% | -1% (4 of 8) |
| TLS, two cores, 100 KB | 30,832 | 25,408 | 35,812 | 116% | -30% (8 of 8) |

- Allium answers more requests per second than nginx in every TLS case measured here. 100 KB
  files, the widest gap until now, went from 83% of nginx to 133% on one core.
- Plain HTTP does not depend on this change. Allium is between 93% and 117% of nginx: behind
  it with a new connection per request and with 100 KB files on two cores, and about level
  or ahead in the other cases.
- These are short runs on a shared cloud host. They do not replace [the gate run](#the-gate-run).

### State kept per worker thread (cloud check, 2026-12-23)

With a second server core Allium gained less than nginx: on every request each core wrote to
memory the other core had just written, and waited for it. Request counters, the count of
requests in flight and the kept replies of small static files are now separate for each
worker thread, and the counters are added up when they are read. AIL main c914473b does the
same for the runtime's own state. Requests per second, medians of 10
to 30 rounds in turn on one 4-core cloud host, no errors
([all runs](../bench/results/2026-12-23-cloud-per-worker/README.md)); "Before" is Allium on
AIL main 26bf1fb1:

| | nginx | Before | After | After, of nginx | CPU per request (lower in) |
|---|---:|---:|---:|---:|---:|
| Plain, two cores, 1 KB | 171,190 | 129,117 | 171,191 | 100% | -24% (10 of 10) |
| Plain, two cores, 100 KB | 67,164 | 63,418 | 65,298 | 97% | -4% (14 of 26) |
| TLS, two cores, 1 KB | 114,034 | 109,109 | 133,451 | 117% | -16% (9 of 10) |
| TLS, two cores, 100 KB | 19,924 | 17,873 | 18,796 | 94% | -5% (6 of 10) |
| Plain, one core, 1 KB | 91,424 | 75,258 | 75,505 | 83% | -6% (18 of 30) |
| Plain, one core, 100 KB | 39,644 | 38,686 | 38,676 | 98% | +5% (4 of 10) |
| TLS, one core, 1 KB | 42,309 | 55,005 | 57,676 | 136% | -7% (8 of 10) |
| TLS, one core, 100 KB | 11,894 | 9,530 | 9,440 | 79% | -1% (12 of 24) |

- With two cores and the 1 KB file Allium uses 16% to 24% less CPU per request and is level
  with nginx or ahead of it. Larger files gain little, since most of their time is copying
  and encrypting.
- With one core nothing changes beyond the noise. This host was noisy, and more so for
  Allium than for nginx: the plain 1 KB row reads 83% of nginx here and 98% on a quieter host
  [the same day](#plain-http-and-tls-on-ail-main-b24eb0c8-cloud-check-2026-12-23), and that
  morning's build was as slow when run again on this host.
- 100 KB files over TLS were the widest gap that both hosts showed. It has since been
  [closed](#plain-http-and-tls-on-ail-main-2a9be56c-cloud-check-2026-12-26).

### Plain HTTP and TLS on AIL main b24eb0c8 (cloud check, 2026-12-23)

AIL main b24eb0c8 encrypts AES-GCM many blocks at once. Requests per second,
medians of 8 rounds in turn on one 4-core cloud host whose CPU has AES-NI and VAES, no
errors ([all runs](../bench/results/2026-12-23-cloud-b24eb0c8-h1/README.md)). "Before" is
Allium on AIL main 44ed17fd.

| Server cores and file | nginx | Before | Now | Now, of nginx |
|---|---:|---:|---:|---:|
| Plain, one core, 1 KB | 93,648 | 92,040 | 91,671 | 98% |
| Plain, one core, 1 KB, new connection per request | 42,905 | 42,470 | 42,448 | 99% |
| Plain, one core, 16 KB | 74,686 | 81,330 | 77,893 | 104% |
| Plain, one core, 100 KB | 46,778 | 44,022 | 45,388 | 97% |
| Plain, two cores, 1 KB | 171,102 | 142,855 | 140,840 | 82% |
| Plain, two cores, 100 KB | 76,924 | 69,400 | 67,458 | 88% |
| TLS, one core, 1 KB | 65,559 | 64,002 | 75,494 | 115% |
| TLS, one core, 1 KB, new connection per request | 4,233 | 5,061 | 4,962 | 117% |
| TLS, one core, 16 KB | 42,280 | 17,764 | 45,384 | 107% |
| TLS, one core, 100 KB | 12,788 | 3,544 | 9,434 | 74% |
| TLS, one core, 1 MB | 1,377 | 358 | 1,430 | 104% |
| TLS, two cores, 1 KB | 137,984 | 100,308 | 114,836 | 83% |
| TLS, two cores, 100 KB | 24,276 | 6,778 | 19,216 | 79% |

- Larger files over TLS are answered 2.6 to 4 times as fast as before. 100 KB files stay
  behind nginx.
- The plain rows do not depend on the AIL change. The 16 KB row used more CPU than before
  in 6 of 8 rounds; the others moved both ways.
- Allium gains less than nginx from a second server core: with the 1 KB file its CPU per
  request grows from 10.9 to 13.8 µs, that of nginx from 10.6 to 11.4 µs. On the slower
  host used for [larger files](#larger-files-cloud-check-2026-12-23) that gap did not show.

### Many proxied connections, and the proxy rows on AIL main 2a9be56c (cloud check, 2026-12-26)

With thousands of connections, AIL's scheduler searched a long list of
waiting tasks each time the proxy waited for a backend. With 6,000 connections
that took a fifth of the server's CPU. The search now starts near the right
place ([kksimp/ail#3164](https://github.com/kksimp/ail/pull/3164)). The proxy
with 6,000 connections, the earlier and the later build in turn on a 4-core
cloud host with two server cores, medians of four rounds
([all runs](../bench/results/2026-12-26-cloud-2a9be56/README.md)):

| | AIL 26bf1fb1 | AIL 2a9be56c | Change |
|---|---:|---:|---:|
| Requests per second | 30,266 | 38,482 | 27% more |
| CPU per request | 66.4 µs | 51.5 µs | 22% less |

Rows 3, 5, 8, 9 and 11, with at most 256 connections, did not change by more
than the runs vary. Against nginx on the same host, 3 runs of 10 s, no errors
([summary](../bench/results/2026-12-26-cloud-2a9be56/summary.md)):

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 3 | Reverse proxy | 170,233 | 67,136 | 39% |
| 5 | HTTP/2 over TLS | 369,543 | 134,783 | 36% |
| 8 | HTTP/3 over QUIC | 373,324 | 97,625 | 26% |
| 9 | Proxy cache hit | 202,338 | 111,246 | 55% |
| 11 | Least-connections balancing | 173,330 | 64,550 | 37% |

This host is much faster than the one of 2026-12-23, and the shares
differ from that table in both directions, so a share depends on the host as
well as on the version. On rows 3 and 11 the load generator was at its limit
with nginx, so nginx could be faster than shown.

### Balancing and the proxy with less work per request (cloud check, 2026-12-26)

Allium before and after the changes below, run in turn on one 4-core cloud host
with two server cores, medians of eight 10-second runs
([all runs](../bench/results/2026-12-26-cloud-proxy-choice/README.md)):

| Row | Before | After | Change |
|---|---:|---:|---:|
| 3, reverse proxy | 69,605 req/s, 28.6 µs | 72,601 req/s, 27.4 µs | 4% more requests |
| 11, least-connections balancing | 66,294 req/s, 30.1 µs | 72,774 req/s, 27.4 µs | 10% more requests |

- `least-conn` over backends of equal weight takes no lock while all of them
  are up. It compares the requests in flight, and equal backends take turns.
- A backend's reply head is checked and split in one pass over its bytes
  instead of three.
- The `date` header of HTTP/2 replies is made once per second for each
  connection. HTTP/2 did not change by more than the runs vary.

Balancing now costs about as much as proxying to one backend. More than half
of what is left is the kernel sending and waking the backend and the client.

A later change the same day finds the backends of a `proxy` line by where the
line is written, instead of comparing all of its settings with the stored ones,
which took longer the more backends there were. Row 11, with 8 backends, went
from 47,193 to 50,051 req/s (6% more, medians of 5 runs in turn, faster in every
run, on a slower host than above).

### HTTP/2 with whole replies, and the proxy rows again (cloud check, 2026-12-23)

Against nginx on one 4-core cloud host with two server cores, 3 runs of 10 s,
no errors, on AIL main 26bf1fb1
([summary](../bench/results/2026-12-23-cloud-26bf1fb/summary.md)):

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 3 | Reverse proxy | 65,292 | 34,380 | 53% |
| 5 | HTTP/2 over TLS | 231,801 | 63,714 | 27% |
| 8 | HTTP/3 over QUIC | 167,680 | 65,283 | 39% |
| 9 | Proxy cache hit | 113,331 | 59,630 | 53% |
| 11 | Least-connections balancing | 65,327 | 26,658 | 41% |

This host was slower than the one behind the
[table for b24eb0c8](#http2-http3-and-the-proxy-rows-on-ail-main-b24eb0c8-cloud-check-2026-12-23),
for nginx as well, so the two tables do not show what changed between the
versions. On rows 8 and 11 the load generator was at its limit with nginx,
and close to it on row 3, so nginx could be faster than shown. Allium's three
HTTP/2 runs were uneven (62,878 to 82,831).

For HTTP/2 the earlier and the later Allium also ran in turn on that host,
nine times each
([all runs](../bench/results/2026-12-23-cloud-26bf1fb/README.md)). The medians:

| | AIL b24eb0c8 | AIL 26bf1fb1 | Change |
|---|---:|---:|---:|
| Requests per second | 40,109 | 65,626 | 64% more |
| CPU per request | 47.7 µs | 29.7 µs | 38% less |

A reply whose body is in memory now reaches the connection's task in one
message instead of four, replies that are ready together share one write, and
AIL no longer builds header maps that Allium does not read
([kksimp/ail#3138](https://github.com/kksimp/ail/pull/3138)).

### HTTP/2, HTTP/3 and the proxy rows on AIL main b24eb0c8 (cloud check, 2026-12-23)

Against nginx on one 4-core cloud host with two server cores, 3 runs of 10 s,
no errors ([summary](../bench/results/2026-12-23-cloud-b24eb0c8/summary.md)):

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 3 | Reverse proxy | 97,279 | 41,952 | 43% |
| 5 | HTTP/2 over TLS | 270,603 | 62,280 | 23% |
| 8 | HTTP/3 over QUIC | 201,087 | 62,544 | 31% |
| 9 | Proxy cache hit | 132,438 | 74,877 | 57% |
| 11 | Least-connections balancing | 76,260 | 32,528 | 43% |

On rows 3 and 11 the load generator was close to its limit with nginx, so
nginx could be faster than shown there.

The same Allium built with the earlier and the later AIL commit, five runs of
each in turn, medians
([all runs](../bench/results/2026-12-23-cloud-b24eb0c8/README.md)):

| Row | AIL 9d55cac9 | AIL b24eb0c8 | Change |
|---|---:|---:|---:|
| 5, HTTP/2 | 31,447 req/s, 61 µs | 48,603 req/s, 39 µs | 55% more requests |
| 8, HTTP/3 | 57,880 req/s, 30 µs | 62,700 req/s, 28 µs | within the noise |

The time is the server's CPU per request. An HTTP/2 request now runs in one
AIL task instead of two
([kksimp/ail#3040](https://github.com/kksimp/ail/pull/3040)). The proxy, cache
and balancing rows did not change by more than the runs vary.

### HTTP/3 on every core (cloud check, 2026-12-22)

One task used to do all of a port's QUIC work, so HTTP/3 stopped getting
faster at about two cores. Each worker thread now has a loop of its own.
Allium before and after, run in turn on one 4-core cloud host, medians of
six runs with two workers and five with three
([all runs](../bench/results/2026-12-22-cloud-h3-loops/README.md)):

| | Before | After |
|---|---:|---:|
| Requests per second, 2 workers | 75,714 | 80,384 |
| Requests per second, 3 workers | 71,879 | 103,253 |
| Mean time of a lone request | 1.12 ms | 0.14 ms |

Runs on this host vary by up to half, so the gain with two workers is
uncertain; the one with three is not. A lone request is quicker because its
reply no longer waits for the loop's next turn.

On the benchmark harness with two server cores, on the same host and day,
nginx answers 284,876 requests per second on this row and Allium 74,675, or
26% ([summary](../bench/results/2026-12-22-cloud-h3-loops/summary.md)). It was
23% in the check below.

### HTTP/2 and HTTP/3 on AIL main d2a59896 (cloud check, 2026-12-22)

Allium at `564ca83` built with each AIL commit, five runs of each in turn on one
4-core cloud host with two server cores
([all runs](../bench/results/2026-12-22-cloud-d2a59896-h2h3/README.md)). Medians;
the time is the server's CPU per request.

| Row | AIL 2cbb1440 | AIL d2a59896 | Change |
|---|---:|---:|---:|
| 5, HTTP/2 | 19,561 req/s, 96 µs | 30,504 req/s, 63 µs | 56% more requests |
| 8, HTTP/3 | 58,357 req/s, 27 µs | 62,093 req/s, 27 µs | 6% more requests |

HTTP/3 was faster in all five rounds, by 6 to 20%, but this host varies about as
much from run to run, so its size is uncertain. An HTTP/2
reply now usually leaves in one write instead of three, and packet encryption no
longer allocates scratch memory
([kksimp/ail#2976](https://github.com/kksimp/ail/pull/2976)).

Memory under a steady HTTP/2 load no longer climbs
([kksimp/ail#2969](https://github.com/kksimp/ail/issues/2969)): 163 to 184 MB
over 2.3 million requests, where the older commit reached 648 MB after 1.3
million.

Against nginx on the same host, 3 runs of 10 s, no errors
([summary](../bench/results/2026-12-22-cloud-d2a59896-h2h3/summary.md)):

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 5 | HTTP/2 over TLS | 324,483 | 33,648 | 10% |
| 8 | HTTP/3 over QUIC | 259,739 | 60,667 | 23% |

### New HTTP/1.1 connections (cloud check, 2026-12-22)

Each accepted connection copied the server's shared state (the handles of its
caches, limits and counters) into the task that serves it. The tasks now share it.
Allium also asks the system for the address a client reached only when a
`proxy_protocol` line or an extension can use it. One server core, the 1 KB
file, a new connection for every request, medians of five runs in turn on one
cloud host ([all runs](../bench/results/2026-12-22-cloud-new-conn/README.md)):

| | nginx | Allium before | Allium after |
|---|---:|---:|---:|
| Requests per second | 43,568 | 30,689 | 37,880 |
| Server CPU per request | 21.6 µs | 32.0 µs | 25.8 µs |

Allium's share of nginx's rate on this workload went from 70% to 87%. In the same
session Allium used less CPU than nginx for a new TLS 1.3 connection per request
(246 µs against 277 µs), and more for kept-alive connections (about 14 to 17 µs
against 10 µs in the clear, 24 µs against 16 µs over TLS).

### Kept-alive HTTP/1.1 requests (cloud check, 2026-12-22)

A reply's head and a small body are now joined in one step, and choosing the route's
handler no longer copies its settings. On one server core with the 1 KB file, Allium's
own code takes about 9% less CPU per request (9.6 µs before, 8.3 µs after, medians of 18
paired runs). Total CPU per request, which includes the system's share, fell by about 4%,
which is within reach of the host's noise
([all runs](../bench/results/2026-12-22-cloud-keepalive/README.md)). nginx remains ahead
on this workload: about 13 µs per request against 19 µs.

### The short path for small static files (cloud check, 2026-12-22)

A small static file's reply is now kept as it was sent and sent again to the next plain
request ([Serving](serving.md#static-files)). One server core, the 1 KB file, kept-alive
connections, medians of 10 rounds in turn on a noisy cloud host
([all runs](../bench/results/2026-12-22-cloud-short-path/README.md)):

| Requests per second | nginx | Allium before | Allium after |
|---|---:|---:|---:|
| Plain HTTP | 65,773 | 42,245 | 59,737 |
| TLS 1.3 | 47,039 | 34,782 | 36,039 |

Within a round, CPU per request fell by about 28% in the clear (lower in 10 of 10) and
11% over TLS (7 of 10). With an access log written to a file the gain was about 3%
(4 of 8), within the noise, because writing the log then cost more than the short path
saved. The next section is about that cost.

### Access log lines (cloud check, 2026-12-22)

Writing an access log line copied the request, the reply's headers and the `log` setting,
and escaped the text one character at a time. A line is now made from them in place, and
text with nothing to escape is used as it is. One server core, the 1 KB file, kept-alive
plain connections, medians of rounds in turn
([all runs](../bench/results/2026-12-22-cloud-access-log/README.md)):

| Requests per second | nginx | Allium before | Allium after |
|---|---:|---:|---:|
| `format combined` | 68,817 | 40,355 | 52,182 |
| `format json` | not run | 26,905 | 55,494 |

Within a round, CPU per request fell by about 25% (lower in 6 of 7) and 51% (6 of 6).
The two rows come from different sessions on a noisy host, so they do not show that JSON
is the faster format.

### HTTP/1.1 on AIL main 44ed17fd (cloud check, 2026-12-23)

This AIL commit reads and answers a kept-alive TLS request with three system calls instead
of four. Requests per second on one server core with the 1 KB file, medians of 6 to 10
rounds in turn ([all runs](../bench/results/2026-12-23-cloud-44ed17fd/README.md)):

| Workload | nginx | Allium, AIL 2c24c859 | Allium, AIL 44ed17fd |
|---|---:|---:|---:|
| Plain, kept alive | 91,438 | 94,218 | 90,651 |
| TLS 1.3, kept alive | 64,266 | 62,339 | 62,522 |
| Plain, new connection | 51,973 | 45,232 | 42,812 |
| TLS 1.3, new connection | 4,915 | 6,156 | 5,840 |

Over 26 paired rounds the new commit used about 10% less CPU per kept-alive TLS request
(lower in 21). The other rows did not change by more than the noise. Allium is level with
nginx, within that noise, on both kept-alive rows, behind it on new plain connections, and
ahead on new TLS connections. The gap to nginx differs between cloud hosts: on the host of
2026-12-22 it was wider.

### The short path for connections that close (cloud check, 2026-12-23)

The short path for small static files now also answers requests with `Connection: close`.
With a new plain connection for every request, one server core and the 1 KB file, Allium
answered 45,280 requests per second, 41,610 before, and nginx 50,086 (medians of 14
rounds in turn). CPU per request fell by about 6% within a round, lower in 11 of 14
([all runs](../bench/results/2026-12-23-cloud-short-path-close/README.md)).

### Larger files (cloud check, 2026-12-23)

The checks above use a 1 KB file. With larger ones Allium was behind nginx, and two
changes close most of that gap:

- The short path now takes files of any size. A reply kept whole is sent as it is, and
  copied only when the second in its `Date` changes. For a file over 64 KiB the head is
  kept, and the file is still looked up, opened and sent with `sendfile` for every request.
- AIL encrypts AES-GCM many blocks at once. The AIL commit Allium pinned that day did not
  have it; [main b24eb0c8](#plain-http-and-tls-on-ail-main-b24eb0c8-cloud-check-2026-12-23) does.

Requests per second, medians of 6 to 8 rounds in turn on one 4-core cloud host
([all runs](../bench/results/2026-12-23-cloud-larger-files/README.md)):

| | nginx | Before | After |
|---|---:|---:|---:|
| Plain, 16 KB, one server core | 31,972 | 28,986 | 34,078 |
| Plain, 100 KB, one server core | 19,375 | 14,908 | 18,000 |
| Plain, 100 KB, two server cores | 29,398 | 25,516 | 29,708 |
| TLS, 16 KB, one server core | 13,916 | 10,005 | 17,665 |
| TLS, 100 KB, one server core | 4,808 | 1,800 | 4,447 |
| TLS, 1 MB, one server core | 483 | 175 | 485 |

The plain rows compare Allium without and with the new short path, the TLS rows the same
Allium, short path included, without and with the AIL change.

### The short path over HTTP/2, and the proxy rows on AIL v0.3.1 (cloud check, 2027-01-01)

Small static files over HTTP/2 now take the short path too: the task that reads the
connection sends the kept reply itself, where each request had a task of its own. Allium
before (AIL v0.3.0) and after (AIL v0.3.1), run in turn on one 4-core cloud host with two
server cores, medians of four 10-second runs
([all runs](../bench/results/2027-01-01-cloud-v031/README.md)):

| HTTP/2, 1 KB file | Before | After |
|---|---:|---:|
| Requests per second | 121,700 | 270,400 |
| Server CPU per request | 15.6 µs | 6.9 µs |

The harness on the same host right before, requests per second, medians of 3:

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 3 | Reverse proxy | 97,216 (load-capped) | 59,100 | 61% or less |
| 5 | HTTP/2 over TLS | 240,170 | 252,144 | 105% (within the spread of the runs) |
| 8 | HTTP/3 over QUIC | 272,358 | 169,034 | 62% |
| 9 | Proxy cache hit | 136,537 | 177,994 | 130% |
| 11 | Least-connections balancing | 95,295 (load-capped) | 57,993 | 61% or less |

The slowest 1% of HTTP/2 requests take 92 ms or more, against 48 ms with nginx: with
6,400 requests open at once, Allium answers them less evenly.

An HTTP/3 packet is now sealed in one step with one copy of its data. Over HTTP/3 that made
no difference beyond the noise of these runs: 118,700 and 119,400 requests per second, 13.6
and 13.1 µs of CPU.

### The short path over HTTP/3 and for cache hits (cloud check, 2026-12-26)

Small static files over HTTP/3, and busy cache hits, now take the short path that small
static files over HTTP/1.1 had: the reply is kept as the bytes that were sent. Rows 8 and 9 on
one 4-core cloud host with two server cores, requests per second
([all runs](../bench/results/2026-12-26-cloud-ready/README.md)):

| Row | nginx | Allium before | Allium after | After, share of nginx |
|---|---:|---:|---:|---:|
| 8, HTTP/3, 1 KB file | 240,738 | 95,418 | 145,225 | 60% |
| 9, cache hit, 1 KB | 164,628 | 71,045 | 151,713 | 92% |

The server uses about a third less CPU per HTTP/3 request, and about half for a cache hit.
Over HTTP/3 the loop that reads the connection sends such a reply itself; it started a task
for each request before. A cache hit is sent again without a lookup for at most a second at a
time ([Caching](serving.md#caching)), so the gain is for objects asked for more than once a
second; others are looked up as before.

### HTTP/3 replies with fewer copies (cloud check, 2026-12-26)

Answering a 1 KB file over HTTP/3 allocated 12.2 KB in 136 pieces. It now takes
10.2 KB in 113, and the server uses about 11% less CPU per request. Allium
before and after the change, run in turn on one 4-core cloud host with two
server cores, medians:

| | Before | After | Runs of each |
|---|---:|---:|---|
| Requests per second | 118,600 | 132,700 | 14 of 5 s |
| Server CPU per request | 13.6 µs | 12.1 µs | 10 of 10 s |

What changed:

- A reply's status and headers are written straight into the frame that is
  sent. They were collected in a list, encoded, and copied into the frame.
- The body goes to the packet writer as it is. It was first joined to the
  headers.
- The `date` header is formatted once per second for each connection, and the
  request's headers are decoded into the list the request keeps.

One of 25 runs of the new build was much slower than the others, at 56,000
requests per second. The next section says why.

### HTTP/3 loops on threads of their own (cloud check, 2026-12-26)

Each HTTP/3 port has one loop per worker thread. A task in AIL stays on the
thread where it first waits, and one thread could start two loops before
another looked for work. That thread then did all of the QUIC work and the
others only answered requests, until the next restart. How often it happened,
in 200 starts:

| Worker threads | Before | After |
|---|---:|---:|
| 2 | 24% | 1% |
| 4 | 88% | 2% |

A loop now keeps its thread at the start until all of its port's loops have
begun, for at most 100 ms. What is left comes from AIL's scheduler, which can
leave two tasks queued together to one thread. With a trial fix there, it did
not happen in 600 starts.

With three threads, that fix and this change, HTTP/3 went from 174,500 to
189,100 requests per second (medians of 12 runs of 5 s of each build in turn).
With two threads the medians differ by less than the runs do.

### HTTP/3 with fewer allocations (cloud check, 2026-12-22)

Answering a 1 KB file over HTTP/3 allocated 49 KB in 566 pieces. It now takes
26 KB in 269, and the same server answers about 1.9 times as many requests.
Allium before and after the change, run in turn on one 4-core cloud host with
two server cores, medians of five 10-second runs
([all runs](../bench/results/2026-12-22-cloud-h3-allocs/README.md)):

| | Before | After |
|---|---:|---:|
| Requests per second | 25,205 | 48,017 |
| Server CPU per request | 62 µs | 33 µs |

What changed:

- A frame's size is computed. It was built and thrown away to be measured.
- Packets waiting for an acknowledgement are moved, not copied, when an ACK
  arrives, and a packet looks only at streams that have something to send.
- A request without a body is turned into a request once. It was done a second
  time to look up its route's body limit.
- A reply of up to 64 KiB that is in memory goes from its task to the
  connection in one message instead of three.

On the benchmark harness, on the same host and day, nginx answers 192,418
requests per second on this row and Allium 45,080, or 23%
([summary](../bench/results/2026-12-22-cloud-h3-allocs/summary.md)). It was 12%
in the check below. About 10 KB of what is still allocated per request is
scratch memory of AIL's packet encryption, which AIL d2a59896 (above) removed.

### HTTP/2 and HTTP/3 on AIL main 2cbb1440 (cloud check, 2026-12-22)

Allium at `0957507` against nginx, on a 4-core cloud host: server on cores 0-1,
load on 2-3, 3 runs of 10 s after a 3 s warm-up, no errors
([summary](../bench/results/2026-12-22-cloud-2cbb-h2h3/summary.md)). Medians in
requests per second.

| Row | Workload | nginx | Allium | Allium's share |
|---|---|---:|---:|---:|
| 5 | HTTP/2 over TLS | 302,451 | 17,348 | 6% |
| 8 | HTTP/3 over QUIC | 204,241 | 23,609 | 12% |

Cloud hosts differ from day to day (nginx's own HTTP/3 number is a third lower
here than on 2026-12-19), so these rows can't be compared with the older tables
on this page. To see what the AIL move did, builds were run in turn on this one
host ([all runs](../bench/results/2026-12-22-cloud-2cbb-h2h3/README.md)):

| Row | AIL 7197243d | AIL 2cbb1440 | Change |
|---|---:|---:|---:|
| 5, HTTP/2 | 15,770 req/s, 118 µs | 20,568 req/s, 93 µs | 30% more requests |
| 8, HTTP/3 | 25,240 req/s, 62 µs | 28,924 req/s, 54 µs | 15% more requests |

The time is the server's CPU per request. On HTTP/2 a waiting task no longer
wakes an operating system thread
([kksimp/ail#2560](https://github.com/kksimp/ail/issues/2560)): thread switches
per request fell from between 3 and 4 to under 1.

QUIC connections now prepare each AES key once, when it is derived, instead of
for every packet (`crypto.aead_key`,
[kksimp/ail#2643](https://github.com/kksimp/ail/issues/2643)). Key setup was
about 2% of the server's CPU and is gone from the profile, but that is too
little to show in requests per second on this host.

Under a steady HTTP/2 load the server's memory grows well past the 128 MB heap
goal: about 830 MB after 1.9 million requests, with both AIL commits. The data
in use stays near 100 MB, so this is the collector's heap and not a leak in
Allium; it was reported as
[kksimp/ail#2969](https://github.com/kksimp/ail/issues/2969) and is fixed in
AIL d2a59896 (above).

### Memory under `Connection: close` (cloud check, 2026-12-22)

Four minutes of one new connection per request, two server cores, the 1 KB
file, two runs of each AIL commit
([samples](../bench/results/2026-12-22-cloud-2cbb/README.md)):

| AIL commit | Connections | req/s | Memory at 240 s | Peak |
|---|---:|---:|---:|---:|
| 7197243d | 9.0-9.2 M | 37,500-38,500 | 860-1,070 MB | 1.2 GB |
| 2cbb1440 | 12.8-13.9 M | 53,300-58,100 | 167-170 MB | 195 MB |

Memory no longer grows with the number of connections a server has ever
accepted ([kksimp/ail#2830](https://github.com/kksimp/ail/issues/2830)).

### Where a proxied request's CPU goes (cloud check, 2026-12-23)

Row 3 in the cloud container (2 server cores, 256 connections, 1 KB replies). nginx spent
about 27 µs of server CPU per request, 7.5 of it outside the kernel; Allium 52 to 58 µs, half
of it outside the kernel.

- The two sends take about 22 µs, most of it in the kernel, and the largest single part is
  waking the process at the other end. Behind Allium the origin and the load generator went to
  sleep 0.73 times per request, behind nginx 0.14 times: requests that come further apart find
  the other end asleep more often, so CPU saved elsewhere also saves wakes.
- Waiting for a socket (parking the task, `epoll_ctl`, resuming it) takes about 8 µs.
- The rest is spread thin: no function of Allium's takes more than 3 µs.

The backend's header fields are now read into the reply they belong to, and the request is no
longer copied before the first backend is tried. Medians of four alternating runs: 57.9 to
54.8 µs per request, which is close to this host's noise.

### What balancing adds to a proxied request (cloud check, 2026-12-23)

Balancing over 8 backends cost Allium about 6 µs of CPU per request more than
proxying to one (63 µs against 57 on that host). More than a third of that
went to finding the `balance` line in the configuration, twice per request.
A group's policy is now read once, when the configuration is loaded. Row 11's
workload on two server cores, the earlier and the later build in turn:

| Round | Before | After |
|---|---:|---:|
| 1 | 28,345 req/s, 69.6 µs | 28,949 req/s, 67.7 µs |
| 2 | 25,280 req/s, 76.3 µs | 31,217 req/s, 62.5 µs |
| 3 | 26,304 req/s, 74.2 µs | 27,882 req/s, 69.3 µs |
| 4 | 26,336 req/s, 74.6 µs | 27,775 req/s, 69.8 µs |
| 5 | 26,451 req/s, 74.6 µs | 29,736 req/s, 66.4 µs |
| Median | 26,336 req/s, 74.6 µs | 28,949 req/s, 67.7 µs |

Plain proxying does not change. Choosing a backend now takes about 3 µs.
Keeping a separate set of idle backend connections for each worker thread was
tried as well and dropped: on two cores it made no difference beyond the noise.

### AI rows, first measurement (2026-12-04)

Rows 16 to 18 at commit `695c673`, on Evas-PC (Windows, WSL2 and Docker;
server cores 0-3, origin 4-7, load 8-23), 5 runs of 30 s, medians. These are
a development check, not the gate baseline; the raw output stays on that
machine.

| Row | Tool | Result | Errors |
|---|---|---|---:|
| 16 | no gateway | first token 20.34 ms, p99 gap 20.84 ms | 0 |
| 16 | Allium | adds 0.41 ms to the first token and 0.58 ms to the p99 gap | 30 |
| 16 | Envoy AI Gateway | adds 3.91 ms and 0.55 ms (leads) | 0 |
| 16 | LiteLLM | adds 38.43 ms and 13.16 ms | 0 |
| 16 | Kong | adds 182.54 ms and 242.84 ms | 0 |
| 17 | Allium | 17,508 req/s, p99 20.59 ms (leads) | 0 |
| 17 | LiteLLM | 254 req/s, p99 2,100 ms | 0 |
| 18 | no gateway | 66,897 calls/s, p99 5.91 ms | 0 |
| 18 | agentgateway | 15,706 calls/s, p99 7.14 ms (leads) | 0 |
| 18 | Allium | 15,565 calls/s, p99 19.18 ms | 30 |

Allium adds the least to a token stream and leads the token-limit row by a
wide margin, but it can't lead rows 16 and 18 yet: six connections in each
run waited without an answer, and its runs spread 22 to 33%. Both come from
the thread-per-connection limit described under
[Allium and concurrency](#what-is-measured). Kong was not measured in row 17
(its token limit needs an Enterprise licence).

## The gate run

Where each kind of run happens (designer, 2026-12-04):

- **Correctness** (does Allium build, pass its tests and answer correctly) is
  checked on the ail-linux VM, a native Linux kernel: `tools/test.sh` and
  `bench/run.sh --quick` there.
- **Numbers** come from Evas-PC under WSL2, as spec 7.3 says, with more runs
  to beat its noise.
- **Fallback:** if WSL2's spread stays above the 2% the gate needs, the gate
  run moves to a cloud container like the ones the development threads use.

For the gate run on Evas-PC:

1. Close other work on the machine, and keep the AIL project's jobs and the
   VMs idle for the run.
2. Set the Windows power plan to High performance (or Ultimate performance)
   and keep the machine plugged in and awake.
3. In WSL2, from the repository root:

   ```sh
   SERVER_CPUS=0-3 UPSTREAM_CPUS=4-7 LOAD_CPUS=8-23 bench/run.sh --gate --label gate
   ```

   `--gate` is 15 runs of 30 s after a 10 s warm-up, about four hours for
   every row.
4. Read `summary.md`. A row where Allium and the leader are within each
   other's spread says *Too close to call*; run that row again with more runs
   (`--rows N --runs 30`) before deciding it.

## Running the benchmarks

On Linux (or WSL2) with Docker running, from the repository root:

```sh
bench/run.sh --list                    # the rows and the tools in each
bench/run.sh                           # every row: 5 runs of 30 s per tool, a little over an hour
bench/run.sh --rows 1,3 --tools nginx,haproxy
bench/run.sh --quick                   # 1 run of 5 s per tool: checks the setup, measures nothing
```

The script sets itself up: it installs `wrk` and `h2load` with apt when they
are missing, generates the test files and an ECDSA P-256 certificate in
`~/.cache/allium/bench/`, pulls the pinned images, and builds H2O once, and
for row 8 an image of h2load with HTTP/3, also once. Each run writes
its raw output to `bench/results/DATE-HOST/` (`--label NAME` replaces the
host name), then writes `summary.md` there: per row and tool, the median of
the runs, their spread, the median p99 latency, errors, and which tool leads.

### Cores

The server, the origin behind proxy rows, and the load generator each get
their own cores, so that the server and not the load generator is the
bottleneck. By default the first half of the cores serve, the next core is
the origin, and the rest generate load. Set them explicitly with taskset
lists; for the gate run on a 24-thread machine:

```sh
SERVER_CPUS=0-3 UPSTREAM_CPUS=4-7 LOAD_CPUS=8-23 bench/run.sh --label gate
```

Each run records how busy the server cores and the load cores were (from
`/proc/stat`). A tool whose load cores averaged 90% or more in any run is
marked *load-capped* in the summary and cannot lead its row: the load
generator, not the server, may have set its number. Re-run that row with more
load cores. Small hosts (4 cores) are fine for checking the harness
but not for numbers: the TLS rows in particular are limited by the client's
own handshakes there.

## What is measured

| Row | Workload | Load | Metric | Compared with |
|---|---|---|---|---|
| 1 | 1 KB static file, HTTP/1.1 keep-alive | wrk, 256 connections | requests/s, p99 | nginx, H2O, OpenLiteSpeed, Caddy |
| 2 | 100 MB static file | wrk, 16 connections | MB/s | nginx, H2O, OpenLiteSpeed |
| 3 | Reverse proxy to one origin, HTTP/1.1 | wrk, 256 connections | requests/s, p99 | HAProxy, nginx, Envoy, Traefik, Caddy |
| 4 | New TLS 1.3 connection per request, ECDSA P-256 | wrk, 256 connections, `Connection: close` | handshakes/s | HAProxy, nginx, H2O |
| 5 | HTTP/2 over TLS | h2load, 64 connections x 100 streams | requests/s, p99 | H2O, nginx, Envoy, HAProxy |
| 8 | HTTP/3 over QUIC, 1 KB file | h2load with HTTP/3, 64 connections x 100 streams | requests/s, p99 | H2O, nginx, Caddy |
| 9 | Proxy cache hit, 1 KB object | wrk, 256 connections | requests/s, p99 | Varnish, nginx |
| 10 | On-the-fly gzip (level 6) of a 100 KB HTML file | wrk, 256 connections | requests/s | nginx, H2O, Caddy |
| 11 | Least-connections balancing over 8 origins | wrk, 256 connections | requests/s, p99 | HAProxy, Envoy, nginx |
| 16 | LLM token streams: 1,000 concurrent streams of 64 tokens, 20 ms apart | bench/aiload | first-token time and p99 gap between tokens, each minus the no-gateway baseline | LiteLLM, Envoy AI Gateway, Kong |
| 17 | Token limit per API key, 10,000 keys, no key at its limit | wrk with a key-spreading script, 256 connections | requests/s, p99 | LiteLLM, Kong (Enterprise, see below) |
| 18 | MCP gateway: `tools/call` in 256 sessions | bench/aiload | calls/s, p99 | agentgateway |

The other rows of the spec join the harness with the features they measure:
6, 7, 12, 13 and 15 need custom clients (idle connections, slowloris, TCP
stream, WebSocket, configuration changes), 14 needs ghz, and 19 needs an address-spreading load script. Brotli joins row 10 with them; the official
nginx image has no brotli module.

Notes on method:

- **Fair setup.** Every tool gets the same cores, files, origin and
  certificate, with access logging off. Each tool's configuration is in
  `bench/tools/TOOL/`, written from that tool's own tuning guidance, with
  worker or thread counts set to the server cores. Versions are pinned in
  [`bench/versions.env`](../bench/versions.env): current stable releases, and
  for H2O its main branch, which its authors recommend over its old releases.
- **Checked responses.** Before timing, the harness checks each tool's
  response: status 200, gzip encoding on row 10, a cache hit on row 9. A tool
  that fails is marked invalid, not timed.
- **Row 4** uses wrk with `Connection: close` rather than h2load, because
  wrk opens a new connection for every request for as long as it runs. wrk
  does not resume TLS sessions, and the servers have session caches and
  tickets off, so every request is a full handshake.
- **Row 5** p99 comes from h2load's per-request log, since h2load prints no
  percentiles itself.
- **Row 8** is row 5's load over HTTP/3. Distribution packages build h2load
  without QUIC, so the harness builds it once in a container
  ([`bench/images/h2load-h3`](../bench/images/h2load-h3/Dockerfile)) from the
  OpenSSL, nghttp3, ngtcp2 and nghttp2 releases pinned in `versions.env`. Its
  response check sends 100 requests over QUIC and wants every one answered
  over HTTP/3, since the TCP check alone would pass a server whose QUIC side
  is off. OpenLiteSpeed, which the spec lists for this row, joins it when its
  HTTP/3 listener has a setup here.
- **The origin** for proxy rows is nginx on its own cores, the same for every
  proxy.
- **The AI rows (16 to 18)** put the mock model and tool server of the tests
  ([`tests/e2e/model.ail`](../tests/e2e/model.ail)) on the origin cores. It
  answers in the OpenAI Chat Completions format and as an MCP server, so no
  real model is called and nothing is paid for. Every gateway is configured
  as an OpenAI-compatible provider pointing at it.
- **Row 16** is measured by [`bench/aiload`](../bench/aiload/aiload.ail),
  which holds 1,000 keep-alive connections, each streaming one reply after
  another, and times every event as its bytes arrive. The `direct` entry is
  the mock model with no gateway; each gateway's row says what it adds to
  the time to the first token and to the p99 gap between tokens. The tool
  that adds least, both together, leads.
- **Row 17** spreads requests over 10,000 API keys
  ([`bench/tools/wrk/keys.lua`](../bench/tools/wrk/keys.lua)), each with a
  token limit no key reaches, so the row measures what counting costs.
  LiteLLM keeps its keys in PostgreSQL; the harness starts one and adds the
  keys. Kong counts tokens per consumer only with its Enterprise plugin
  (`ai-rate-limiting-advanced`), so Kong runs in this row only when
  `KONG_LICENSE_DATA` holds a licence; otherwise it is listed as skipped.
- **Row 18** opens one MCP session per connection and calls a tool in a loop.
  The spec compares the fastest open-source MCP gateway at M10; agentgateway
  is the candidate today, and others can join the row.
- **Allium and concurrency.** Until AIL tasks can wait on the network
  without holding a thread ([kksimp/ail#2224](https://github.com/kksimp/ail/issues/2224);
  see [serving.md](serving.md#concurrency)), Allium serves only as many
  connections at once as AIL's thread pool holds. In rows 16 to 18 (256
  and 1,000 connections) a few connections wait for the whole run without
  an answer and count as errors, and Allium's numbers swing from run to
  run. A tool with any errors can't lead a row, so Allium can't pass these
  rows until that runtime change lands.
- **Checked setups.** Every AI gateway's configuration has run on a
  benchmark host (2026-12-04); only LiteLLM needed changes (a master key, and
  time for its database setup).
