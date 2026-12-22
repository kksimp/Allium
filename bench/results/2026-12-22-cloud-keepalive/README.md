# Kept-alive requests with fewer copies (2026-12-22)

Allium before (main at `bfaad63`) and after the change, both built with AIL main
`2cbb14401`, on one 4-core cloud host. The server runs on core 0 (`workers 1`) and wrk
with 2 threads and 256 connections on cores 2-3; the 1 KB file; no errors. 18 pairs of
2 s runs, each after a 1 s warm-up; in the first 9 pairs the new build ran first, in the
last 9 the old one. CPU is the server's own, from `/proc/PID/stat`, per request.

| | Before (median) | After (median) | Median change within a pair | Lower in |
|---|---:|---:|---:|---:|
| CPU in Allium's own code | 9.59 µs | 8.29 µs | -9% | 14 of 18 |
| CPU in all, with the system's share | 21.18 µs | 18.73 µs | -4% | 11 of 18 |

The host was noisy: runs of one build differ by up to a factor of 1.8, so the change in
total CPU is likely but not certain. In a separate session of 9 rounds nginx 1.24.0 used
13.4 µs (3.1 µs of its own code), Allium before 21.1 µs and after 18.7 µs.

| Pair | Before: CPU, own, req/s | After: CPU, own, req/s |
|---:|---|---|
| 1 | 22.18, 8.78, 45,184 | 21.44, 9.54, 46,245 |
| 2 | 29.29, 12.33, 34,277 | 15.75, 6.85, 62,632 |
| 3 | 21.29, 10.00, 46,205 | 15.01, 6.42, 66,593 |
| 4 | 19.05, 8.42, 51,733 | 25.79, 11.69, 39,089 |
| 5 | 19.57, 9.25, 51,460 | 19.63, 8.15, 50,632 |
| 6 | 21.07, 9.90, 46,745 | 26.44, 10.73, 37,916 |
| 7 | 22.26, 9.35, 44,583 | 22.49, 10.12, 44,134 |
| 8 | 20.79, 8.95, 48,099 | 17.21, 7.72, 55,752 |
| 9 | 22.07, 9.94, 45,489 | 19.31, 9.32, 51,699 |
| 10 | 18.76, 8.68, 53,181 | 17.86, 8.44, 55,226 |
| 11 | 16.98, 8.32, 57,512 | 15.38, 6.69, 64,508 |
| 12 | 22.59, 9.89, 43,954 | 19.51, 8.59, 51,347 |
| 13 | 23.85, 10.75, 42,075 | 15.69, 7.14, 63,322 |
| 14 | 21.98, 10.44, 45,195 | 16.75, 7.37, 59,404 |
| 15 | 20.46, 9.82, 48,919 | 21.20, 9.44, 47,078 |
| 16 | 16.55, 7.70, 60,042 | 17.05, 7.36, 57,172 |
| 17 | 18.26, 9.27, 54,570 | 18.14, 8.12, 54,968 |
| 18 | 22.08, 10.04, 44,474 | 22.86, 9.51, 43,866 |
