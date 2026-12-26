# Benchmark results: cloud-2a9be56

Measured 2026-12-26T01:24:45Z on Intel(R) Xeon(R) Processor @ 2.30GHz (4 cores, Linux 6.18.44-fc-v5705 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 170,233 | 3.0% | 14.93 | 99% | 98% | 3 | 0 | load-capped |
| allium | 67,136 | 11.2% | 6.60 | 99% | 68% | 3 | 0 | ok |

Leads the row: **allium** (67,136 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 369,543 | 10.9% | 32.52 | 90% | 78% | 3 | 0 | ok |
| allium | 134,783 | 21.1% | 93.25 | 96% | 29% | 3 | 0 | ok |

Leads the row: **nginx** (369,543 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 373,324 | 18.5% | 22.07 | 87% | 75% | 3 | 0 | ok |
| allium | 97,625 | 6.6% | 62.93 | 80% | 40% | 3 | 0 | ok |

Leads the row: **nginx** (373,324 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 202,338 | 6.3% | 4.82 | 100% | 69% | 3 | 0 | ok |
| allium | 111,246 | 0.9% | 5.05 | 99% | 43% | 3 | 0 | ok |

Leads the row: **nginx** (202,338 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 173,330 | 13.9% | 11.42 | 99% | 98% | 3 | 0 | load-capped |
| allium | 64,550 | 1.7% | 9.69 | 99% | 65% | 3 | 0 | ok |

Leads the row: **allium** (64,550 req/s).
