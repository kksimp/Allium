# Benchmark results: evas-gate-baseline

Measured 2026-12-04T07:34:52Z on AMD Ryzen 9 5900X 12-Core Processor (24 cores, Linux 6.18.58.1-microsoft-standard-WSL2 x86_64).
Server cores 0-3, origin cores 4-7, load cores 8-23 (proxy rows: 8-23); 5 x 30s after 5s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| h2o | 84,902 | 5.0% | 7.80 |  |  | 5 | 0 | ok |
| nginx | 73,921 | 23.4% | 26.73 |  |  | 5 | 0 | ok |
| openlitespeed | 69,839 | 18.9% | 19.12 |  |  | 5 | 0 | ok |
| caddy | 26,919 | 18.9% | 41.21 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for static rows yet |

Leads the row: **h2o** (84,902 req/s).

## Row 2: 100 MB static file, 16 connections

| Tool | MB/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| openlitespeed | 23,808 | 24.3% | 354.08 |  |  | 5 | 0 | ok |
| nginx | 19,046 | 17.2% | 127.70 |  |  | 5 | 0 | ok |
| h2o | 11,151 | 26.4% | 213.60 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for static rows yet |

Leads the row: **openlitespeed** (23,808 MB/s).

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| haproxy | 45,879 | 23.0% | 15.71 |  |  | 5 | 0 | ok |
| nginx | 32,014 | 14.8% | 57.64 |  |  | 5 | 0 | ok |
| envoy | 17,041 | 28.1% | 27.95 |  |  | 5 | 0 | ok |
| traefik | 15,139 | 16.5% | 56.49 |  |  | 5 | 0 | ok |
| caddy | 10,578 | 41.9% | 81.75 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for proxy rows yet |

Leads the row: **haproxy** (45,879 req/s).

## Row 4: New TLS 1.3 connections (ECDSA P-256), one request each

| Tool | handshakes/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| h2o | 7,242 | 9.9% | 32.33 |  |  | 5 | 0 | ok |
| nginx | 4,769 | 14.8% | 77.43 |  |  | 5 | 0 | ok |
| haproxy | 3,712 | 16.9% | 76.61 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for tls rows yet |

Leads the row: **h2o** (7,242 handshakes/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| h2o | 608,807 | 20.4% | 11.54 |  |  | 5 | 0 | ok |
| nginx | 260,501 | 13.4% | 80.66 |  |  | 5 | 0 | ok |
| haproxy | 225,763 | 13.1% | 49.18 |  |  | 5 | 0 | ok |
| envoy | 168,853 | 54.9% | 64.66 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for tls rows yet |

Leads the row: **h2o** (608,807 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 86,238 | 4.3% | 22.60 |  |  | 5 | 0 | ok |
| varnish | 58,683 | 16.3% | 59.64 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for cache rows yet |

Leads the row: **nginx** (86,238 req/s).

## Row 10: On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| caddy | 3,505 | 16.0% | 220.23 |  |  | 5 | 0 | ok |
| nginx | 1,500 | 10.5% | 314.99 |  |  | 5 | 0 | ok |
| h2o | 1,402 | 6.4% | 239.43 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for gzip rows yet |

Leads the row: **caddy** (3,505 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| haproxy | 53,043 | 11.1% | 8.50 |  |  | 5 | 0 | ok |
| nginx | 49,144 | 7.4% | 25.42 |  |  | 5 | 0 | ok |
| envoy | 29,899 | 2.0% | 13.63 |  |  | 5 | 0 | ok |
| allium | | | | | | 0 | | skipped: no Allium config for balance rows yet |

Leads the row: **haproxy** (53,043 req/s).
