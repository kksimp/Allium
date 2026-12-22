# Benchmark results: cloud-h3-allocs

Measured 2026-12-22T13:04:09Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v4990 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 192,418 | 4.5% | 38.93 | 87% | 83% | 3 | 0 | ok |
| allium | 45,080 | 7.0% | 656.44 | 78% | 43% | 3 | 0 | ok |

Leads the row: **nginx** (192,418 req/s).
