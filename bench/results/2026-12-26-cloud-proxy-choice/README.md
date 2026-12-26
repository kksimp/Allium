# Balancing and the proxy with less work per request (2026-12-26)

"Before" is Allium main at `bae539d`; "after" adds the one-pass reply head, least-connections
without a lock, and the HTTP/2 date kept per connection. Both are built with AIL
`2a9be56c`. One 4-core cloud host: the server on cores 0-1 (`workers 2`), nginx as
the backends on core 2, wrk with 256 kept-alive connections on core 3, a 1 KB file.
The builds ran in turn, 10 s each after a 2 s warm-up. CPU is the server's own, in µs
per request. The host was noisy: its speed moved by up to a third between rounds.

| Row | Build | Requests per second | CPU |
|---|---|---:|---:|
| balance | before | 44227 | 45.1 |
| proxy | before | 53954 | 37.0 |
| balance | after | 65815 | 30.3 |
| proxy | after | 66796 | 29.8 |
| balance | before | 60334 | 33.0 |
| proxy | before | 53760 | 37.1 |
| balance | after | 67475 | 29.5 |
| proxy | after | 65169 | 30.6 |
| balance | before | 60273 | 33.1 |
| proxy | before | 65400 | 30.5 |
| balance | after | 63638 | 31.3 |
| proxy | after | 75428 | 26.4 |
| balance | before | 67789 | 29.4 |
| proxy | before | 73514 | 27.1 |
| balance | after | 73490 | 27.1 |
| proxy | after | 74165 | 26.9 |
| balance | before | 67606 | 29.5 |
| proxy | before | 72909 | 27.3 |
| balance | after | 73766 | 27.0 |
| proxy | after | 74181 | 26.8 |
| balance | before | 67415 | 29.6 |
| proxy | before | 73007 | 27.3 |
| balance | after | 73876 | 27.0 |
| proxy | after | 71808 | 27.8 |
| balance | before | 66344 | 30.0 |
| proxy | before | 68817 | 28.9 |
| balance | after | 73070 | 27.2 |
| proxy | after | 73356 | 27.2 |
| balance | before | 66243 | 30.1 |
| proxy | before | 70393 | 28.3 |
| balance | after | 72477 | 27.5 |
| proxy | after | 71845 | 27.7 |
