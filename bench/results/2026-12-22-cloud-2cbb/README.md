# Server memory over 4 minutes of `Connection: close`, AIL 7197243d against 2cbb1440, 2026-12-22

Cloud container, 4 cores. The same Allium source built with each AIL commit;
`workers 2` on cores 0-1, `wrk -t2 -c64 -H 'Connection: close' -d240s` on the
1 KB file on cores 2-3, two runs of each, alternating. [`samples.txt`](samples.txt)
holds resident memory and accepted connections (from `/proc/net/snmp`
`PassiveOpens`) every 15 seconds; [`mem4.sh`](mem4.sh) is the script (run it
next to a `static2.conf` that serves `/1k.bin` on port 18080).

| Run | Connections | req/s | RSS at 60 s / 120 s / 240 s | 60 s after the load | Peak |
|---|---:|---:|---|---:|---:|
| 7197243d, run 1 | 9.2 M | 38,500 | 285 / 521 / 857 MB | 802 MB | 1,195 MB |
| 7197243d, run 2 | 9.0 M | 37,500 | 501 / 479 / 1,068 MB | 1,068 MB | 1,198 MB |
| 2cbb1440, run 1 | 13.9 M | 58,100 | 166 / 167 / 170 MB | 170 MB | 193 MB |
| 2cbb1440, run 2 | 12.8 M | 53,300 | 161 / 165 / 167 MB | 167 MB | 195 MB |

The growth was AIL's socket table, which kept one slot for every connection
ever accepted ([kksimp/ail#2830](https://github.com/kksimp/ail/issues/2830),
fixed). 2cbb1440 also carries other runtime changes, so the higher request rate
is not attributed to that fix.
