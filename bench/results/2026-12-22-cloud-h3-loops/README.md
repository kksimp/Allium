# HTTP/3 with one loop per worker thread (2026-12-22)

`summary.md` and `row8` are `bench/run.sh --rows 8 --tools nginx,allium
--runs 3 --duration 10 --warmup 3` with the change.

The tables below compare Allium `39a15e1` with the same commit and the
change, both built with AIL `2c24c859`, run in turn on one 4-core cloud host:
h2load on core 3 (`-c 64 -m 100 -D 10`, after a 2 s warm-up). CPU is the
server's own, from `/proc/PID/stat`, per request.

## `workers 2`, server on cores 0-1

| Round | Before | After |
|---|---:|---:|
| 1 | 80,039, 21.7 µs | 72,039, 22.4 µs |
| 2 | 51,637, 31.9 µs | 88,729, 22.1 µs |
| 3 | 76,987, 22.0 µs | 94,646, 20.7 µs |
| 4 | 74,442, 23.1 µs | 65,794, 25.5 µs |
| 5 | 45,599, 33.8 µs | 93,059, 21.1 µs |
| 6 | 77,386, 21.7 µs | 67,987, 28.8 µs |
| Median | 75,714, 22.6 µs | 80,384, 22.2 µs |

## `workers 3`, server on cores 0-2

| Round | Before | After |
|---|---:|---:|
| 1 | 61,112, 31.6 µs | 118,084, 24.4 µs |
| 2 | 72,357, 27.1 µs | 117,248, 24.6 µs |
| 3 | 74,015, 27.0 µs | 69,927, 26.5 µs |
| 4 | 71,879, 25.7 µs | 95,345, 28.0 µs |
| 5 | 64,346, 29.9 µs | 103,253, 27.5 µs |
| Median | 71,879, 27.1 µs | 103,253, 26.5 µs |

## One request at a time

One client with one request in flight: mean time for a request 1.12 ms
before, 0.14 ms after.
