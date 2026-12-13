# Benchmark results: cloud-h1-batch1

Measured 2026-12-13T06:41:06Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 71,167 | 3.8% | 23.28 | 97% | 63% | 3 | 0 | ok |

Leads the row: **allium** (71,167 req/s).

## Row 2: 100 MB static file, 16 connections

| Tool | MB/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 1,679 | 1.2% | 1860.00 | 22% | 100% | 3 | 0 | load-capped |

## Row 10: On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 30,916 | 3.3% | 23.93 | 95% | 48% | 3 | 0 | ok |

Leads the row: **allium** (30,916 req/s).
