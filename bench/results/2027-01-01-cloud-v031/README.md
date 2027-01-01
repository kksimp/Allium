# Proxy, HTTP/2, HTTP/3, cache and balancing on AIL v0.3.1 (2027-01-01)

Rows 3, 5, 8, 9 and 11 of the harness, nginx and Allium on AIL v0.3.1 ([summary](summary.md)).
One 4-core cloud host, server on cores 0-1, origin on core 2, load on cores 2-3, 3 runs of
8 s after a 2 s warm-up. In rows 3 and 11 nginx had the load cores at 95%, so its own limit
may be higher.

After that, Allium main at `0bc837b` on AIL v0.3.0 (before) and this build (after), in turn,
10 s each with the load on core 3. CPU is the server's own, in µs per request:

| Row | Build | Requests per second | CPU |
|---|---|---:|---:|
| HTTP/2 | before | 114877 | 16.5 |
| HTTP/2 | after | 262049 | 7.1 |
| HTTP/2 | before | 121680 | 15.6 |
| HTTP/2 | after | 261119 | 7.1 |
| HTTP/2 | before | 121815 | 15.5 |
| HTTP/2 | after | 278667 | 6.7 |
| HTTP/2 | before | 126088 | 15.0 |
| HTTP/2 | after | 279854 | 6.6 |
| HTTP/3 | before | 109067 | 15.4 |
| HTTP/3 | after | 123423 | 12.9 |
| HTTP/3 | before | 128834 | 12.8 |
| HTTP/3 | after | 99299 | 13.3 |
| HTTP/3 | before | 123055 | 13.7 |
| HTTP/3 | after | 115467 | 13.3 |
| HTTP/3 | before | 114309 | 13.5 |
| HTTP/3 | after | 129736 | 12.0 |
