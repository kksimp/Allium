# Benchmark results: cloud-1210a

Measured 2026-12-12T01:48:48Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 130,421 | 7.6% | 2.00 | 65% | 100% | 3 | 0 | load-capped |
| allium | 51,746 | 0.8% | 22.93 | 97% | 48% | 3 | 0 | ok |

Leads the row: **allium** (51,746 req/s).

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 128,880 | 5.3% | 14.68 | 99% | 92% | 3 | 0 | load-capped |
| allium | 24,089 | 4.7% | 34.81 | 96% | 26% | 3 | 0 | ok |

Leads the row: **allium** (24,089 req/s).

## Row 4: New TLS 1.3 connections (ECDSA P-256), one request each

| Tool | handshakes/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 2,463 | 3.6% | 127.01 | 82% | 100% | 3 | 0 | load-capped |
| nginx | 1,859 | 1.8% | 63.63 | 36% | 100% | 3 | 0 | load-capped |

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 235,110 | 3.6% | 19.68 | 66% | 90% | 3 | 0 | load-capped |
| allium | 1,755 | 23.8% | 4827.32 | 97% | 8% | 3 | 0 | ok |

Leads the row: **allium** (1,755 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 136,656 | 2.9% | 2.03 | 76% | 100% | 3 | 0 | load-capped |
| allium | 52,128 | 7.6% | 24.21 | 96% | 50% | 3 | 0 | ok |

Leads the row: **allium** (52,128 req/s).

## Row 10: On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 31,938 | 5.7% | 30.96 | 95% | 43% | 3 | 0 | ok |
| nginx | 655 | 5.3% | 7830.00 | 100% | 4% | 3 | 0 | ok |

Leads the row: **allium** (31,938 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 125,770 | 6.1% | 15.35 | 99% | 91% | 3 | 0 | load-capped |
| allium | 21,176 | 0.4% | 39.29 | 96% | 25% | 3 | 0 | ok |

Leads the row: **allium** (21,176 req/s).
