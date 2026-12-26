# The short path over HTTP/3 and for cache hits (2026-12-26)

Rows 8 and 9 of the harness: nginx and Allium with the short path ([summary](summary.md)),
then Allium main at `fa78f46` right after ([summary](before/summary.md)). Both Alliums are
built with AIL `2a9be56c`. One 4-core cloud host, server on cores 0-1, origin on core 2, load
on cores 2-3, 3 runs of 10 s after a 3 s warm-up.

Before that, the two builds alone, in turn, 10 s each with the load on core 3. CPU is the
server's own, in µs per request:

| Row | Build | Requests per second | CPU |
|---|---|---:|---:|
| HTTP/3 | before | 94306 | 20.8 |
| HTTP/3 | after | 100835 | 13.9 |
| HTTP/3 | before | 92151 | 21.0 |
| HTTP/3 | after | 104210 | 13.6 |
| HTTP/3 | before | 96510 | 19.2 |
| HTTP/3 | after | 107755 | 13.4 |
| cache hit | before | 81005 | 24.6 |
| cache hit | after | 175612 | 9.9 |
| cache hit | before | 105274 | 18.9 |
| cache hit | after | 164075 | 10.9 |
| cache hit | before | 86648 | 23.0 |
| cache hit | after | 150122 | 9.7 |
