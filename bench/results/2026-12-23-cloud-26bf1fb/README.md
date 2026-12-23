# HTTP/2, HTTP/3 and proxy rows on AIL 26bf1fb1 (2026-12-23)

`summary.md` and the `row` directories are `bench/run.sh --rows 3,5,8,9,11
--tools nginx,allium --runs 3 --duration 10 --warmup 3` on Allium `1bd451d`,
which pins AIL `26bf1fb1`.

The host slowed down during the day, so numbers here can only be compared
with others from the same table.

## HTTP/2, the earlier and the later build in turn

"Before" is Allium with AIL `b24eb0c8`, "after" is Allium `1bd451d`. Server
on cores 0-1, h2load `-c 64 -m 100`, the 1 KB file over TLS 1.3. CPU is the
server's own, from `/proc/PID/stat`, per request.

| Load | Round | Before | After |
|---|---|---:|---:|
| one thread, 10 s | 1 | 40,264, 47.2 µs | 61,151, 29.9 µs |
| | 2 | 41,565, 45.8 µs | 78,008, 25.1 µs |
| | 3 | 43,446, 43.8 µs | 71,084, 27.4 µs |
| one thread, 7 s | 1 | 39,726, 47.8 µs | 64,831, 30.5 µs |
| | 2 | 39,808, 47.9 µs | 67,199, 29.2 µs |
| | 3 | 39,792, 47.7 µs | 77,748, 25.2 µs |
| two threads, 7 s | 1 | 45,506, 41.9 µs | 65,626, 29.7 µs |
| | 2 | 40,109, 47.8 µs | 64,996, 30.0 µs |
| | 3 | 39,493, 48.6 µs | 61,454, 31.0 µs |

One load thread ran on core 3, two threads on cores 2 and 3 as in the harness.
