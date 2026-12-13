# Benchmark results: cloud-h1-batch3

Measured 2026-12-13T07:07:05Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 84,805 | 7.9% | 16.68 | 97% | 72% | 3 | 0 | ok |

Leads the row: **allium** (84,805 req/s).
