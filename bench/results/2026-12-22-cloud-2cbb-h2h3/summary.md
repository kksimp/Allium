# Benchmark results: cloud-2cbb-h2h3

Measured 2026-12-22T12:05:53Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v4990 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 302,451 | 24.0% | 36.40 | 86% | 85% | 3 | 0 | ok |
| allium | 17,348 | 4.1% | 488.96 | 94% | 29% | 3 | 0 | ok |

Leads the row: **nginx** (302,451 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 204,241 | 17.2% | 40.53 | 88% | 82% | 3 | 0 | ok |
| allium | 23,609 | 14.3% | 1369.23 | 78% | 32% | 3 | 0 | ok |

Leads the row: **nginx** (204,241 req/s).
