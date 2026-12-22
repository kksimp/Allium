# HTTP/2 and HTTP/3 across the AIL pin move (2026-12-22)

`summary.md`, `row5` and `row8` are `bench/run.sh --rows 5,8 --tools nginx,allium
--runs 3 --duration 10 --warmup 3` on Allium `0957507` (AIL main `2cbb14401`).

The tables below compare server builds run in turn on the same 4-core cloud
host: server on cores 0-1, h2load on core 3 (`-c 64 -m 100 -D 10`, after a 2 s
warm-up). CPU is the server's own, from `/proc/PID/stat`, per request.

- `7197243d`, `2cbb1440`: Allium `51f8d3b` built with that AIL commit
- `prepared keys`: Allium `0957507`, built with AIL `2cbb14401`

## HTTP/2, requests per second and CPU per request

| Round | 7197243d | 2cbb1440 |
|---|---:|---:|
| 1 | 17,757, 105.3 µs | 20,568, 92.9 µs |
| 2 | 14,985, 124.1 µs | 19,711, 97.1 µs |
| 3 | 13,083, 143.9 µs | 19,446, 97.9 µs |
| 4 | 15,770, 117.6 µs | 23,268, 82.6 µs |
| 5 | 16,590, 112.2 µs | 22,266, 86.2 µs |
| Median | 15,770, 117.6 µs | 20,568, 92.9 µs |

Voluntary context switches per request, three 5 s runs each: 3.15, 4.12, 3.38
on 7197243d; 0.20, 0.82, 0.16 on 2cbb1440.

Resident memory of one server process over eight 12 s rounds, against requests
served so far:

| Round | 7197243d | 2cbb1440 |
|---|---:|---:|
| 1 | 193k, 292 MB | 266k, 292 MB |
| 2 | 385k, 372 MB | 519k, 417 MB |
| 3 | 592k, 478 MB | 751k, 547 MB |
| 4 | 808k, 585 MB | 974k, 658 MB |
| 5 | 1,010k, 568 MB | 1,198k, 632 MB |
| 6 | 1,204k, 630 MB | 1,439k, 669 MB |
| 7 | 1,397k, 654 MB | 1,683k, 697 MB |
| 8 | 1,569k, 945 MB | 1,921k, 831 MB |

## HTTP/3, requests per second and CPU per request

| Round | 7197243d | 2cbb1440 | prepared keys |
|---|---:|---:|---:|
| 1 | 24,786, 63.1 µs | 31,170, 49.6 µs | 31,953, 49.0 µs |
| 2 | 30,732, 50.5 µs | 31,748, 48.4 µs | 28,052, 56.1 µs |
| 3 | 25,236, 60.7 µs | 31,330, 50.2 µs | 29,258, 54.1 µs |
| 4 | 25,244, 62.5 µs | 26,504, 60.8 µs | 27,910, 55.6 µs |
| 5 | 29,159, 54.5 µs | 26,678, 57.2 µs | 29,230, 53.4 µs |
| 6 | 22,885, 67.2 µs | 24,736, 61.9 µs | 26,316, 59.1 µs |
| Median | 25,240, 61.6 µs | 28,924, 53.7 µs | 28,641, 54.9 µs |

An earlier set of five pairs gave 2cbb1440 a median of 27,324 req/s and 56.7 µs,
and prepared keys 28,120 req/s and 56.2 µs. In a `perf` profile of each build,
the AES key setup functions (`aes_setup`, `aes_hw_sub`, `aes_sub4`) took about
1.8% of the samples on 2cbb1440 and do not appear with prepared keys.
