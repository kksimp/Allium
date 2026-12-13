# Benchmark results: cloud-h3

Measured 2026-12-13T08:51:42Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 3-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| h2o | 376,338 | 1.2% | 20.65 | 67% | 87% | 3 | 0 | ok |
| nginx | 352,153 | 3.4% | 21.86 | 85% | 84% | 3 | 0 | ok |
| caddy | 23,224 | 2.2% | 545.40 | 97% | 17% | 3 | 0 | ok |
| allium | 3,931 | 45.3% | 7349.63 | 71% | 10% | 3 | 0 | ok |

Leads the row: **h2o** (376,338 req/s).
