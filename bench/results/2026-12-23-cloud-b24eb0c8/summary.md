# Benchmark results: cloud-b24eb0c8

Measured 2026-12-23T10:19:22Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v5705 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 97,279 | 10.9% | 17.54 | 98% | 95% | 3 | 0 | load-capped |
| allium | 41,952 | 8.2% | 19.20 | 99% | 71% | 3 | 0 | ok |

Leads the row: **allium** (41,952 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 270,603 | 17.6% | 42.09 | 84% | 86% | 3 | 0 | ok |
| allium | 62,280 | 6.3% | 114.39 | 95% | 34% | 3 | 0 | ok |

Leads the row: **nginx** (270,603 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 201,087 | 5.9% | 41.82 | 85% | 85% | 3 | 0 | ok |
| allium | 62,544 | 8.0% | 104.38 | 84% | 46% | 3 | 0 | ok |

Leads the row: **nginx** (201,087 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 132,438 | 4.9% | 8.07 | 99% | 70% | 3 | 0 | ok |
| allium | 74,877 | 5.0% | 7.82 | 99% | 49% | 3 | 0 | ok |

Leads the row: **nginx** (132,438 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 76,260 | 2.3% | 23.72 | 95% | 91% | 3 | 0 | load-capped |
| allium | 32,528 | 5.4% | 16.00 | 99% | 64% | 3 | 0 | ok |

Leads the row: **allium** (32,528 req/s).
