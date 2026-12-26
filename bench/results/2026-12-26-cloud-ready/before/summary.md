# Benchmark results: cloud-before

Measured 2026-12-26T06:38:13Z on Intel(R) Xeon(R) Processor @ 2.30GHz (4 cores, Linux 6.18.44-fc-v5705 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 95,418 | 3.0% | 57.69 | 94% | 48% | 3 | 0 | ok |

Leads the row: **allium** (95,418 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 71,045 | 0.5% | 7.01 | 100% | 36% | 3 | 0 | ok |

Leads the row: **allium** (71,045 req/s).
