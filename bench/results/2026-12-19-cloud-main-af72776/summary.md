# Benchmark results: cloud-main-af72776

Measured 2026-12-19T08:53:37Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v3140 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 3-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 113,913 | 14.7% | 16.49 | 97% | 86% | 3 | 0 | ok |
| allium | 46,978 | 3.6% | 19.56 | 99% | 46% | 3 | 0 | ok |

Leads the row: **nginx** (113,913 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 310,364 | 11.2% | 39.14 | 87% | 84% | 3 | 0 | ok |
| allium | 15,076 | 8.6% | 776.17 | 93% | 27% | 3 | 0 | ok |

Leads the row: **nginx** (310,364 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 295,668 | 17.8% | 28.96 | 87% | 83% | 3 | 0 | ok |
| allium | 30,261 | 14.1% | 1106.73 | 74% | 29% | 3 | 0 | ok |

Leads the row: **nginx** (295,668 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 155,372 | 0.8% | 3.40 | 84% | 100% | 3 | 0 | load-capped |
| allium | 93,927 | 8.5% | 12.78 | 98% | 76% | 3 | 0 | ok |

Leads the row: **allium** (93,927 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 132,252 | 7.4% | 16.48 | 99% | 90% | 3 | 0 | load-capped |
| allium | 41,850 | 3.0% | 23.64 | 98% | 42% | 3 | 0 | ok |

Leads the row: **allium** (41,850 req/s).
