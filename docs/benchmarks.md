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
has the spread and p99 of each, and the raw output is beside it. Allium joins each row as the milestone that builds its feature lands:
static files in M2, TLS and HTTP/2 in M3, proxying in M4, caching and
compression in M5.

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
Before the gate run the noise must come down, by more runs, a quiet host
with a fixed power plan, or native Linux instead of WSL2 (an open question for
the designer, since spec 7.3 names Evas-PC under WSL2).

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
`~/.cache/allium/bench/`, pulls the pinned images, and builds H2O once. Each run writes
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
| 9 | Proxy cache hit, 1 KB object | wrk, 256 connections | requests/s, p99 | Varnish, nginx |
| 10 | On-the-fly gzip (level 6) of a 100 KB HTML file | wrk, 256 connections | requests/s | nginx, H2O, Caddy |
| 11 | Least-connections balancing over 8 origins | wrk, 256 connections | requests/s, p99 | HAProxy, Envoy, nginx |

The other rows of the spec join the harness with the features they measure:
6, 7, 12, 13, 15, 16 and 18 need custom clients (idle connections, slowloris,
TCP stream, WebSocket, configuration changes, LLM streaming, MCP), 8 needs an
HTTP/3 build of h2load, 14 needs ghz, and 17 and 19 need key- and
address-spreading load scripts. Brotli joins row 10 with them; the official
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
- **The origin** for proxy rows is nginx on its own cores, the same for every
  proxy.
