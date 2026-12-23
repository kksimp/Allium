# The short path for connections that close (2026-12-23)

Allium before (main at `e8d4822`) and after its short path for small static files also
answers `Connection: close` requests, both built with AIL main `44ed17fd`, and nginx 1.24.0
with one worker and no `open_file_cache`, on one 4-core cloud host. The server runs on
core 0 (`workers 1`), wrk with 2 threads and 64 connections on cores 2-3; the 1 KB file
over plain HTTP, a new connection for every request; no errors. 14 rounds of 2 s runs in
turn, each after a 1 s warm-up, in both orders. CPU is the server's own, from
`/proc/PID/stat`, per request.

| Median | nginx | Before | After | Change within a round | Lower in |
|---|---:|---:|---:|---:|---:|
| Requests per second | 50,086 | 41,610 | 45,280 | | |
| CPU in all | 19.2 µs | 23.6 µs | 21.6 µs | -6% | 11 of 14 |
| CPU in its own code | 3.5 µs | 7.6 µs | 6.2 µs | -21% | 14 of 14 |

An AIL build without the `shutdown` call before each `close` was tried too: 3% less CPU
(lower in 3 of 6), within the noise, so it was dropped. The call wakes a task blocked on
a connection that another task closes (kksimp/ail#2404).

Every run (CPU in all, CPU in its own code, requests per second):

| Build | Runs |
|---|---|
| nginx | 19.1, 3.8, 51020; 18.3, 3.0, 53095; 20.3, 3.4, 48176; 17.5, 3.3, 54017; 18.6, 3.5, 50549; 18.1, 3.8, 52216; 17.8, 3.7, 54910; 19.2, 3.6, 49623; 21.2, 3.0, 44185; 19.0, 3.5, 52079; 21.6, 3.4, 44626; 22.6, 3.7, 42320; 21.6, 3.8, 45145; 19.5, 2.8, 49119 |
| Before | 21.8, 8.6, 45475; 25.9, 7.3, 37868; 23.6, 7.5, 41780; 20.1, 7.2, 48885; 25.3, 7.6, 38792; 21.1, 7.9, 46217; 21.9, 7.5, 44814; 24.0, 7.6, 40784; 24.5, 8.0, 39992; 22.2, 7.9, 43901; 24.2, 7.0, 40654; 23.6, 8.3, 41203; 23.6, 7.8, 41440; 22.2, 7.1, 44146 |
| After | 21.9, 5.4, 45037; 23.7, 5.8, 41337; 21.0, 6.6, 46727; 21.5, 5.9, 45487; 20.7, 7.4, 47419; 20.4, 5.6, 48131; 22.8, 6.3, 42953; 19.7, 6.0, 49783; 24.3, 6.3, 40321; 21.1, 6.3, 46184; 21.9, 6.3, 44886; 21.2, 6.4, 46237; 22.1, 6.1, 44216; 21.8, 5.2, 45072 |
