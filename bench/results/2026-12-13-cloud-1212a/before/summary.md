# Benchmark results: cloud-1212a

Measured 2026-12-13T06:02:04Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 142,871 | 3.0% | 2.13 | 68% | 100% | 3 | 0 | load-capped |
| allium | 59,542 | 7.2% | 26.41 | 97% | 55% | 3 | 0 | ok |

Leads the row: **allium** (59,542 req/s).

## Row 2: 100 MB static file, 16 connections

| Tool | MB/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 1,812 | 11.3% | 2070.00 | 24% | 100% | 3 | 0 | load-capped |
| allium | 1,720 | 10.7% | 1820.00 | 27% | 100% | 3 | 0 | load-capped |

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 117,705 | 3.1% | 16.12 | 98% | 89% | 3 | 0 | ok |
| allium | 25,381 | 4.5% | 36.83 | 97% | 29% | 3 | 0 | ok |

Leads the row: **nginx** (117,705 req/s).

## Row 4: New TLS 1.3 connections (ECDSA P-256), one request each

| Tool | handshakes/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 2,116 | 11.4% | 263.08 | 86% | 99% | 3 | 0 | load-capped |
| nginx | 1,826 | 5.3% | 63.91 | 42% | 100% | 3 | 0 | load-capped |

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 233,916 | 20.3% | 21.04 | 74% | 91% | 3 | 0 | load-capped |
| allium | 4,506 | 4.7% | 1657.42 | 96% | 19% | 3 | 0 | ok |

Leads the row: **allium** (4,506 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 138,993 | 1.3% | 2.58 | 79% | 99% | 3 | 0 | load-capped |
| allium | 54,759 | 8.1% | 24.25 | 96% | 55% | 3 | 0 | ok |

Leads the row: **allium** (54,759 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 118,640 | 10.0% | 15.16 | 99% | 88% | 3 | 0 | ok |
| allium | 22,684 | 5.4% | 40.03 | 96% | 27% | 3 | 0 | ok |

Leads the row: **nginx** (118,640 req/s).
