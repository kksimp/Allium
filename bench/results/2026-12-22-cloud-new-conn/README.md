# New connections without a copy of the shared state (2026-12-22)

Allium before (main at `e87c053`) and after the change, both built with AIL main
`2cbb14401`, and nginx 1.24.0 with one worker, on one 4-core cloud host. The server
runs on core 0 (`workers 1`) and wrk with 2 threads on cores 2-3; the 1 KB file; no
errors. The three take turns, each run after a 1 s warm-up. CPU is the server's own,
from `/proc/PID/stat`, per request, and every number is a median.

| Workload | Runs | nginx | Before | After |
|---|---|---:|---:|---:|
| `Connection: close`, 64 connections | 5 of 3 s | 43,568 req/s, 21.6 µs | 30,689 req/s, 32.0 µs | 37,880 req/s, 25.8 µs |
| Keep-alive, 256 connections | 6 of 3 s | not run | 66,352 req/s, 14.9 µs | 69,964 req/s, 14.2 µs |

Shorter runs (3 of 2 s) of the other rows, where the change is not expected to show:

| Workload | nginx | Before | After |
|---|---:|---:|---:|
| Keep-alive | 102,151 req/s, 9.7 µs | 65,435 req/s, 15.3 µs | 58,661 req/s, 17.0 µs |
| Keep-alive over TLS 1.3 | 61,906 req/s, 16.1 µs | 41,271 req/s, 24.1 µs | 40,539 req/s, 24.4 µs |
| New TLS 1.3 connection per request | 3,606 req/s, 277 µs | 3,841 req/s, 240 µs | 3,958 req/s, 246 µs |

The two keep-alive results disagree about the sign of the difference, so it is noise.
