# HTTP/2 and HTTP/3 across the AIL pin move to d2a59896 (2026-12-22)

`summary.md`, `row5` and `row8` are `bench/run.sh --rows 5,8 --tools nginx,allium
--runs 3 --duration 10 --warmup 3` on Allium `564ca83` built with AIL main
`d2a598960`.

The tables below compare Allium `564ca83` built with each AIL commit, run in
turn on the same 4-core cloud host: server on cores 0-1, h2load on core 3
(`-c 64 -m 100 -D 10`, after a 2 s warm-up). CPU is the server's own, from
`/proc/PID/stat`, per request.

## HTTP/2, requests per second and CPU per request

| Round | 2cbb1440 | d2a59896 |
|---|---:|---:|
| 1 | 22,003, 85.8 µs | 23,615, 81.3 µs |
| 2 | 25,486, 73.9 µs | 30,682, 63.1 µs |
| 3 | 19,561, 96.3 µs | 30,504, 63.4 µs |
| 4 | 18,575, 102.1 µs | 31,512, 61.1 µs |
| 5 | 17,016, 112.5 µs | 29,946, 64.5 µs |
| Median | 19,561, 96.3 µs | 30,504, 63.4 µs |

## HTTP/3, requests per second and CPU per request

| Round | 2cbb1440 | d2a59896 |
|---|---:|---:|
| 1 | 51,662, 30.3 µs | 55,283, 28.7 µs |
| 2 | 52,462, 29.9 µs | 57,196, 28.4 µs |
| 3 | 62,402, 26.0 µs | 74,888, 22.6 µs |
| 4 | 58,357, 27.1 µs | 62,093, 26.6 µs |
| 5 | 61,072, 26.3 µs | 68,579, 24.5 µs |
| Median | 58,357, 27.1 µs | 62,093, 26.6 µs |

## HTTP/2 memory

Resident memory of one server process over six 12 s rounds, against requests
served so far:

| Round | 2cbb1440 | d2a59896 |
|---|---:|---:|
| 1 | 251k, 306 MB | 412k, 163 MB |
| 2 | 450k, 390 MB | 748k, 168 MB |
| 3 | 653k, 390 MB | 1,149k, 171 MB |
| 4 | 887k, 391 MB | 1,556k, 172 MB |
| 5 | 1,054k, 389 MB | 1,917k, 174 MB |
| 6 | 1,267k, 648 MB | 2,259k, 184 MB |
