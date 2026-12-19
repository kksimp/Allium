# One core, AIL seed 2026.12.12a (AIL 028f6b47) against 2026.12.13a (AIL 80078fc9), 2026-12-19

Cloud container, 4 cores. Allium main (8a65d9d) built with each AIL; `workers 1` on core 0, wrk -t2 on cores 2-3, 6 s runs alternated three times. Columns: label, req/s, server CPU µs per request (from /proc/PID/stat), peak RSS MB. OLD lines are 12.12a, NEW lines 12.13a.

```
== static.conf http://127.0.0.1:18080/1k.bin -c256
OLD 47736 20 141
NEW 50302 19 136
OLD 51475 19 141
NEW 53784 18 136
OLD 52289 18 142
NEW 56034 17 136
== static.conf http://127.0.0.1:18080/1k.bin -c64 -H Connection:close
OLD 47680 20 140
NEW 55131 17 134
OLD 50423 19 140
NEW 60091 16 134
OLD 53585 18 140
NEW 59659 16 134
== tls.conf https://127.0.0.1:18443/1k.bin -c64 -H Connection:close
OLD 38826 25 137
NEW 37670 26 133
OLD 35891 27 137
NEW 37806 26 133
OLD 35591 27 137
NEW 38460 25 133
== http close
OLD 11455 85 2730
NEW 20980 46 289
OLD 11487 86 2757
NEW 21028 46 287
OLD 9662 102 1951
NEW 21254 46 255
== tls close
OLD 1837 530 858
NEW 3968 249 136
OLD 1711 581 901
NEW 3740 261 156
OLD 1903 520 916
NEW 4112 240 137
```

The second and third blocks passed `-H Connection:close` as two words, so they are keep-alive runs too; the last two blocks are the real `Connection: close` runs (-c32).
