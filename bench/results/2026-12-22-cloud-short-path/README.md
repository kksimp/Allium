# The short path for small static files (2026-12-22)

Allium before (main at `33c2dcd`) and with the short path, both built with AIL main
`2cbb14401`, and nginx 1.24.0 with one worker and no `open_file_cache`, on one 4-core
cloud host. The server runs on core 0 (`workers 1`), wrk with 2 threads and 256
kept-alive connections on cores 2-3; the 1 KB file; no errors. 2 s runs in turn, each
after a 1 s warm-up; half of the rounds in one order, half in the other. CPU is the
server's own, from `/proc/PID/stat`, per request. The host was noisy, so the last two
columns compare the two builds within each round.

| Workload | nginx | Before | After | Median change | Lower in |
|---|---:|---:|---:|---:|---:|
| Plain | 65,772 req/s, 14.8 µs | 42,245 req/s, 22.7 µs | 59,736 req/s, 16.2 µs | -28% CPU | 10 of 10 |
| TLS 1.3 | 47,038 req/s, 20.6 µs | 34,782 req/s, 28.1 µs | 36,039 req/s, 26.7 µs | -11% CPU | 7 of 10 |
| Plain, access log to a file | not run | 30,448 req/s, 32.6 µs | 33,172 req/s, 30.1 µs | -3% CPU | 4 of 8 |

Plain, each round (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| nginx | 14.9, 3.4, 65739; 15.7, 3.2, 57418; 13.9, 3.1, 67339; 14.7, 3.5, 66980; 15.2, 3.5, 65806; 13.1, 3.0, 75273; 16.6, 4.3, 59453; 14.2, 3.6, 67390; 20.7, 6.0, 46822; 13.3, 2.8, 63830 |
| Before | 18.4, 8.5, 54386; 25.1, 10.4, 38253; 23.3, 10.8, 39793; 24.4, 10.9, 40371; 23.4, 10.3, 42599; 20.9, 10.6, 41891; 20.0, 8.8, 49081; 26.3, 11.0, 37366; 20.7, 10.0, 47398; 22.1, 10.1, 44015 |
| After | 15.2, 6.2, 65185; 16.1, 7.0, 62398; 14.8, 5.6, 54304; 17.2, 7.4, 56934; 16.6, 6.6, 60002; 16.4, 6.1, 59471; 17.2, 6.9, 53952; 14.8, 6.1, 67235; 16.0, 6.2, 55385; 16.3, 7.6, 60299 |

TLS 1.3, each round (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| nginx | 18.2, 8.9, 54665; 20.4, 9.6, 46783; 21.4, 10.1, 46228; 20.2, 9.8, 48785; 21.6, 10.0, 45662; 21.3, 9.9, 46808; 18.7, 8.2, 52761; 25.0, 11.2, 40178; 20.8, 10.0, 47269; 16.5, 7.3, 59488 |
| Before | 33.5, 18.2, 29502; 39.9, 21.5, 24811; 43.9, 25.9, 22640; 31.4, 18.7, 31404; 28.2, 15.8, 34438; 27.2, 14.8, 35808; 21.4, 12.3, 45301; 25.3, 13.6, 38674; 28.0, 16.2, 35126; 27.2, 15.9, 35721 |
| After | 32.9, 17.7, 30082; 26.8, 14.9, 36559; 26.7, 15.1, 35447; 27.8, 14.5, 35519; 23.6, 12.0, 41011; 24.4, 13.5, 40766; 25.9, 12.6, 38255; 29.9, 16.4, 33087; 30.6, 16.1, 32239; 23.3, 11.9, 41653 |

Plain, access log to a file, each round (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| Before | 32.4, 16.7, 30626; 33.2, 17.6, 29760; 33.5, 16.7, 29622; 32.7, 17.6, 30270; 30.1, 15.5, 32979; 27.0, 14.8, 36758; 34.6, 18.5, 28939; 29.9, 16.1, 33436 |
| After | 34.6, 17.1, 28787; 28.0, 13.5, 35127; 29.5, 15.4, 33805; 30.8, 14.9, 32539; 30.7, 14.6, 31840; 27.5, 13.7, 36142; 34.8, 18.3, 28817; 25.2, 12.9, 39481 |
