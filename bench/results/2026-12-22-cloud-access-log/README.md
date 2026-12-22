# Cheaper access log lines (2026-12-22)

Allium before (main at `e82ac38`) and after the change, both built with AIL main
`2cbb14401`, and nginx 1.24.0 with one worker and `access_log ... combined`, unbuffered,
on one 4-core cloud host. The server runs on core 0 (`workers 1`), wrk with 2 threads and
256 kept-alive connections on cores 2-3; the 1 KB file over plain HTTP; no errors. 2 s
runs in turn, each after a 1 s warm-up, in both orders. CPU is the server's own, from
`/proc/PID/stat`, per request. The host was noisy, so the last two columns compare the
two builds within each round.

| Access log | nginx | Before | After | Median change | Lower in |
|---|---:|---:|---:|---:|---:|
| `format combined` | 68,817 req/s, 14.5 µs | 40,355 req/s, 24.6 µs | 52,182 req/s, 19.1 µs | -25% CPU | 6 of 7 |
| `format json` | not run | 26,905 req/s, 36.9 µs | 55,494 req/s, 18.3 µs | -51% CPU | 6 of 6 |

`format combined`, each round (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| nginx | 12.0, 3.4, 80586; 12.0, 3.7, 82228; 16.3, 5.1, 60417; 15.2, 5.5, 64888; 13.1, 4.6, 75796; 22.1, 5.8, 45270; 14.5, 4.5, 68817 |
| Before | 34.7, 18.2, 28877; 29.8, 14.8, 33061; 24.6, 12.3, 40355; 20.4, 10.6, 48044; 23.0, 11.4, 42927; 25.3, 13.4, 39281; 23.8, 12.6, 41933 |
| After | 17.1, 7.5, 58047; 14.9, 6.4, 66302; 29.5, 11.5, 33511; 19.2, 8.9, 51891; 14.5, 6.4, 68532; 19.1, 8.1, 52182; 19.9, 8.0, 49519 |

`format json`, each round (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| Before | 34.9, 20.8, 28364; 37.3, 23.2, 26376; 38.2, 23.0, 26086; 36.6, 22.1, 27434; 32.2, 18.5, 30111; 45.3, 27.1, 22012 |
| After | 15.3, 6.8, 65041; 24.3, 11.0, 41238; 20.9, 10.3, 47848; 15.2, 7.3, 65422; 21.1, 10.2, 47302; 15.7, 7.4, 63140 |
