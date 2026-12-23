# Benchmark results: cloud-26bf1fb

Measured 2026-12-23T16:00:21Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v5705 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 65,292 | 5.7% | 17.76 | 95% | 89% | 3 | 0 | ok |
| allium | 34,380 | 6.8% | 25.70 | 98% | 67% | 3 | 0 | ok |

Leads the row: **nginx** (65,292 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 231,801 | 6.4% | 46.55 | 88% | 85% | 3 | 0 | ok |
| allium | 63,714 | 31.3% | 173.33 | 93% | 31% | 3 | 0 | ok |

Leads the row: **nginx** (231,801 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 167,680 | 11.9% | 41.86 | 81% | 91% | 3 | 0 | load-capped |
| allium | 65,283 | 3.2% | 120.00 | 92% | 51% | 3 | 0 | ok |

Leads the row: **allium** (65,283 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 113,331 | 9.9% | 8.99 | 99% | 73% | 3 | 0 | ok |
| allium | 59,630 | 4.3% | 19.21 | 99% | 48% | 3 | 0 | ok |

Leads the row: **nginx** (113,331 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 65,327 | 5.0% | 17.08 | 95% | 90% | 3 | 0 | load-capped |
| allium | 26,658 | 10.9% | 21.48 | 99% | 58% | 3 | 0 | ok |

Leads the row: **allium** (26,658 req/s).
