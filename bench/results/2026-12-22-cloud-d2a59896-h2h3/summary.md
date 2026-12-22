# Benchmark results: cloud-d2a59896-h2h3

Measured 2026-12-22T20:22:32Z on Intel(R) Xeon(R) Processor @ 2.30GHz (4 cores, Linux 6.18.44-fc-v4990 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 324,483 | 12.4% | 32.24 | 88% | 82% | 3 | 0 | ok |
| allium | 33,648 | 5.4% | 249.87 | 95% | 24% | 3 | 0 | ok |

Leads the row: **nginx** (324,483 req/s).

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 259,739 | 19.5% | 28.51 | 87% | 81% | 3 | 0 | ok |
| allium | 60,667 | 19.6% | 428.50 | 81% | 37% | 3 | 0 | ok |

Leads the row: **nginx** (259,739 req/s).
