# HTTP/2, HTTP/3 and proxy rows on AIL b24eb0c8 (2026-12-23)

`summary.md` and the `row` directories are `bench/run.sh --rows 3,5,8,9,11
--tools nginx,allium --runs 3 --duration 10 --warmup 3` on Allium `2c525d3`
with the AIL pin moved to `b24eb0c8`.

The tables below compare Allium `2c525d3` built with each AIL commit, run in
turn on one 4-core cloud host: server on cores 0-1, load on core 3, 10 s after
a 2 s warm-up. HTTP/2 and HTTP/3 use h2load (`-c 64 -m 100`), the other rows
wrk with 256 connections. CPU is the server's own, from `/proc/PID/stat`, per
request.

## HTTP/2 and HTTP/3

| Round | HTTP/2, 9d55cac9 | HTTP/2, b24eb0c8 | HTTP/3, 9d55cac9 | HTTP/3, b24eb0c8 |
|---|---:|---:|---:|---:|
| 1 | 32,219, 60.0 µs | 53,854, 35.4 µs | 58,117, 27.9 µs | 74,667, 25.7 µs |
| 2 | 31,613, 60.9 µs | 51,983, 36.4 µs | 68,312, 28.4 µs | 62,700, 26.9 µs |
| 3 | 31,447, 61.4 µs | 48,603, 39.2 µs | 57,232, 33.3 µs | 52,087, 33.0 µs |
| 4 | 28,157, 68.4 µs | 47,354, 40.1 µs | 53,778, 30.4 µs | 54,040, 35.7 µs |
| 5 | 21,972, 77.9 µs | 45,738, 41.4 µs | 57,880, 32.4 µs | 66,339, 27.6 µs |
| Median | 31,447, 61.4 µs | 48,603, 39.2 µs | 57,880, 30.4 µs | 62,700, 27.6 µs |

## Proxy, cache hit and balancing

Requests per second, lowest to highest.

| Row | 9d55cac9 | b24eb0c8 |
|---|---|---|
| 3, proxy | 38,264, 38,704, 41,056 | 35,103, 39,055, 40,602 |
| 9, cache hit | 67,963, 68,384, 72,944, 75,084, 77,039, 77,196, 82,971, 84,033 | 68,374, 70,323, 71,359, 71,932, 74,765, 77,513, 78,268, 79,688 |
| 11, balancing | 30,839, 32,242, 34,874 | 32,095, 32,205, 32,334 |
