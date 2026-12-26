# HTTP/2, HTTP/3 and proxy rows on AIL 2a9be56c (2026-12-26)

`summary.md` and the `row` directories are `bench/run.sh --rows 3,5,8,9,11
--tools nginx,allium --runs 3 --duration 10 --warmup 3` on Allium `6293328`,
which pins AIL `2a9be56c`.

The tables below compare two builds in turn on the same 4-core cloud host:
"before" is Allium `75bfbdb` with AIL `26bf1fb1`, "after" is Allium `6293328`.
Server on cores 0-1, origin on core 2, load on core 3. CPU is the server's
own, from `/proc/PID/stat`, per request.

## Proxy, 6,000 connections

wrk with one thread, 6 s after a 1 s warm-up.

| Round | Before | After |
|---|---:|---:|
| 1 | 34,240, 58.5 µs | 36,479, 54.5 µs |
| 2 | 23,393, 84.6 µs | 35,477, 55.6 µs |
| 3 | 27,458, 72.4 µs | 40,484, 48.5 µs |
| 4 | 33,073, 60.3 µs | 43,639, 45.0 µs |

## The benchmark rows

10 s after a 2 s warm-up: wrk with 256 connections, or h2load `-c 64 -m 100`.

| Row | Round | Before | After |
|---|---|---:|---:|
| 3, proxy | 1 | 60,876, 32.7 µs | 66,687, 29.8 µs |
| | 2 | 63,814, 31.2 µs | 61,534, 32.4 µs |
| | 3 | 63,376, 31.5 µs | 56,439, 35.3 µs |
| 5, HTTP/2 | 1 | 125,347, 15.8 µs | 132,108, 15.0 µs |
| | 2 | 118,283, 16.8 µs | 131,226, 15.2 µs |
| | 3 | 113,310, 17.5 µs | 119,793, 16.6 µs |
| 8, HTTP/3 | 1 | 111,999, 17.5 µs | 100,556, 16.5 µs |
| | 2 | 91,929, 21.5 µs | 100,880, 16.5 µs |
| | 3 | 77,020, 21.1 µs | 101,792, 19.3 µs |
| 9, cache hit | 1 | 110,214, 18.0 µs | 122,635, 16.2 µs |
| | 2 | 113,257, 17.6 µs | 119,186, 16.7 µs |
| | 3 | 112,782, 17.6 µs | 95,840, 20.7 µs |
| 11, balancing | 1 | 58,680, 34.0 µs | 65,192, 30.6 µs |
| | 2 | 57,278, 34.8 µs | 60,987, 32.7 µs |
| | 3 | 59,155, 33.7 µs | 55,588, 35.8 µs |
