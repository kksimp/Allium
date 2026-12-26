# Benchmark results: cloud-ready

Measured 2026-12-26T06:35:39Z on Intel(R) Xeon(R) Processor @ 2.30GHz (4 cores, Linux 6.18.44-fc-v5705 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 240,738 | 0.8% | 34.20 | 90% | 89% | 3 | 0 | ok |
| allium | 145,225 | 8.1% | 44.66 | 87% | 58% | 3 | 0 | ok |

Leads the row: **nginx** (240,738 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 164,628 | 5.9% | 5.07 | 100% | 67% | 3 | 0 | ok |
| allium | 151,713 | 4.1% | 3.02 | 100% | 70% | 3 | 0 | ok |

Leads the row: **nginx** (164,628 req/s).
