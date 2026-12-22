# HTTP/3 with fewer allocations (2026-12-22)

`summary.md` and `row8` are `bench/run.sh --rows 8 --tools nginx,allium --runs 3
--duration 10 --warmup 3` on this change, with AIL main `2cbb14401`.

The table compares Allium before (main at `dcd8d79`) and after the change, both
built with AIL `2cbb14401` and run in turn on the same 4-core cloud host: server
on cores 0-1, h2load on core 3 (`-c 64 -m 100 -D 10`, after a 2 s warm-up, the
1 KB file). CPU is the server's own, from `/proc/PID/stat`, per request.

| Round | Before | After |
|---|---:|---:|
| 1 | 20,472 req/s, 72.6 µs | 54,087 req/s, 30.2 µs |
| 2 | 28,989 req/s, 53.9 µs | 47,996 req/s, 33.2 µs |
| 3 | 24,163 req/s, 62.7 µs | 48,795 req/s, 33.7 µs |
| 4 | 25,205 req/s, 61.7 µs | 47,619 req/s, 33.8 µs |
| 5 | 27,260 req/s, 57.2 µs | 48,017 req/s, 33.3 µs |
| Median | 25,205 req/s, 61.7 µs | 48,017 req/s, 33.3 µs |

Memory allocated per request, counted with a debugger over 300 requests on one
connection (10 at a time): 49.3 KB in 566 allocations before, 26.4 KB in 269
after.
