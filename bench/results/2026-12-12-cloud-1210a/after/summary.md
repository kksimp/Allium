# Benchmark results: cloud-1210a-after

Measured 2026-12-12T02:19:35Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v1607 x86_64).
Server cores 0-1, origin cores 2, load cores 3 (proxy rows: 3); 3 x 10s after 3s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 1: 1 KB static file, HTTP/1.1 keep-alive, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 127,822 | 2.4% | 2.06 | 66% | 100% | 3 | 0 | load-capped |
| allium | 49,938 | 7.5% | 33.40 | 96% | 49% | 3 | 0 | ok |

Leads the row: **allium** (49,938 req/s).

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 120,593 | 1.9% | 14.78 | 99% | 91% | 3 | 0 | load-capped |
| allium | 21,595 | 8.2% | 39.28 | 96% | 27% | 3 | 0 | ok |

Leads the row: **allium** (21,595 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 223,646 | 5.0% | 20.28 | 65% | 88% | 3 | 0 | ok |
| allium | 2,302 | 16.3% | 3122.33 | 97% | 10% | 3 | 0 | ok |

Leads the row: **nginx** (223,646 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 130,876 | 3.7% | 2.38 | 77% | 100% | 3 | 0 | load-capped |
| allium | 49,461 | 7.1% | 24.87 | 96% | 49% | 3 | 0 | ok |

Leads the row: **allium** (49,461 req/s).

## Row 10: On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 24,874 | 6.5% | 36.47 | 96% | 38% | 3 | 0 | ok |
| nginx | 613 | 2.2% | 7790.00 | 100% | 5% | 3 | 0 | ok |

Leads the row: **allium** (24,874 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 120,080 | 7.4% | 15.56 | 99% | 90% | 3 | 0 | load-capped |
| allium | 18,403 | 4.0% | 55.38 | 96% | 21% | 3 | 0 | ok |

Leads the row: **allium** (18,403 req/s).
