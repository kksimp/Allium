# Benchmark results: cloud-v031

Measured 2027-01-01T23:43:40Z on Intel(R) Xeon(R) Processor @ 2.10GHz (4 cores, Linux 6.18.44-fc-v5796 x86_64).
Server cores 0-1, origin cores 2, load cores 2-3 (proxy rows: 2-3); 3 x 8s after 2s warm-up.
Medians of the runs; spread is (max - min) / median. Cores busy is the highest per-run mean; a tool whose load cores reached 90% is load-capped and can't lead. Raw output is next to this file.

## Row 3: Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 97,216 | 11.7% | 13.89 | 96% | 95% | 3 | 0 | load-capped |
| allium | 59,100 | 15.7% | 9.32 | 99% | 76% | 3 | 0 | ok |

Leads the row: **allium** (59,100 req/s).

## Row 5: HTTP/2 over TLS, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 252,144 | 8.3% | 92.33 | 81% | 50% | 3 | 0 | ok |
| nginx | 240,170 | 20.4% | 48.13 | 88% | 81% | 3 | 0 | ok |

Leads the row: **allium** (252,144 req/s).
Too close to call: nginx is within the run-to-run spread of allium; measure again with more runs.

## Row 8: HTTP/3 over QUIC, 64 connections x 100 streams

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 272,358 | 11.8% | 30.76 | 86% | 85% | 3 | 0 | ok |
| allium | 169,034 | 6.6% | 42.25 | 85% | 62% | 3 | 0 | ok |

Leads the row: **nginx** (272,358 req/s).

## Row 9: Proxy cache hit, 1 KB object, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| allium | 177,994 | 5.9% | 3.04 | 99% | 75% | 3 | 0 | ok |
| nginx | 136,537 | 2.6% | 5.68 | 99% | 67% | 3 | 0 | ok |

Leads the row: **allium** (177,994 req/s).

## Row 11: Least-connections balancing across 8 upstreams, 256 connections

| Tool | req/s (median) | Spread | p99 ms (median) | Server cores busy | Load cores busy | Runs | Errors | Status |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| nginx | 95,295 | 36.1% | 14.97 | 97% | 95% | 3 | 0 | load-capped |
| allium | 57,993 | 1.4% | 9.64 | 99% | 74% | 3 | 0 | ok |

Leads the row: **allium** (57,993 req/s).
