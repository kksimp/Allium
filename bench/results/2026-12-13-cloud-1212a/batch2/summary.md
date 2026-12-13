# Benchmark results: cloud-h1-batch2

Measured 2026-12-13T06:56:46Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 76,183 | 13.4% | 21.74 | 97% | 65% | 3 | 0 | ok |

Leads the row: **allium** (76,183 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 4,423 | 11.9% | 2025.74 | 96% | 17% | 3 | 0 | ok |

Leads the row: **allium** (4,423 req/s).

## Row 10: On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 32,502 | 12.8% | 33.34 | 97% | 49% | 3 | 0 | ok |

Leads the row: **allium** (32,502 req/s).
