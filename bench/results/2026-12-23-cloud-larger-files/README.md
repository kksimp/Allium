# Larger files, and two server cores (2026-12-23)

nginx 1.24.0 (one worker per server core, no `open_file_cache`) and Allium on one 4-core
cloud host. The server runs on core 0 (`workers 1`) or on cores 0-1 (`workers 2`), wrk
with 2 threads on cores 2-3, with 64 connections (256 for two server cores), all kept
open. Each run lasts 1 s after a warm-up of 0.5 s (2 s for the 1 KB file on one core).
The servers run in turn, in both orders; no errors. CPU is the server's own, from
`/proc/PID/stat`, per request; its change is the median of the changes within each round.

Plain HTTP: Allium main at `ac13dbca` before, and with the short path for larger files
after, both built with AIL main `44ed17fd`.

| Median requests per second | nginx | Before | After | After, of nginx | CPU | Lower in |
|---|---:|---:|---:|---:|---:|---:|
| 16 KB, one core | 31,972 | 28,986 | 34,078 | 107% | -19% | 7 of 8 |
| 100 KB, one core | 19,375 | 14,908 | 18,000 | 93% | -22% | 8 of 8 |
| 100 KB, two cores | 29,398 | 25,516 | 29,708 | 101% | -20% | 6 of 6 |
| 1 KB, two cores | 55,494 | 57,214 | 58,432 | 105% | -6% | 4 of 6 |

The 1 KB file on one core did not change: the CPU was lower in 7 of 14 rounds.

TLS 1.3: that same Allium built with AIL main `44ed17fd` before, and with the AIL change
"AES-GCM: many blocks at once" on top of it after. That change is not in the AIL commit
Allium pins yet. The host's CPU has AES-NI but not VAES, which the change also uses.

| Median requests per second | nginx | Before | After | After, of nginx | CPU | Lower in |
|---|---:|---:|---:|---:|---:|---:|
| 16 KB, one core | 13,916 | 10,005 | 17,665 | 127% | -43% | 8 of 8 |
| 100 KB, one core | 4,808 | 1,800 | 4,447 | 92% | -57% | 8 of 8 |
| 1 MB, one core | 483 | 175 | 485 | 100% | -66% | 7 of 7 |
| 1 KB, two cores | 43,154 | 48,146 | 54,504 | 126% | -5% | 3 of 6 |

This host was slower and noisier than those of the days before, and the gap to nginx
differs between hosts, so the 1 KB rows do not replace the earlier ones.

Every run (CPU in µs, requests per second):

| Case | Build | Runs |
|---|---|---|
| Plain, 16 KB, one core | nginx | 32.3, 30591; 35.2, 28400; 25.8, 37535; 31.2, 31682; 28.7, 34433; 34.4, 28431; 27.9, 35465; 30.7, 32262 |
| Plain, 16 KB, one core | before | 33.8, 28941; 56.5, 16616; 41.3, 23987; 32.3, 30937; 30.7, 31667; 43.4, 23255; 33.1, 29892; 34.7, 29032 |
| Plain, 16 KB, one core | after | 30.6, 32500; 35.0, 28781; 27.7, 35656; 27.1, 36440; 32.4, 30827; 37.1, 26705; 24.2, 40352; 26.8, 37232 |
| Plain, 100 KB, one core | nginx | 50.0, 19795; 52.2, 18955; 48.3, 20265; 55.2, 17887; 56.0, 17302; 46.3, 21172; 53.8, 18235; 49.0, 20218 |
| Plain, 100 KB, one core | before | 70.7, 14003; 78.0, 12684; 78.1, 12778; 86.4, 11437; 61.2, 16332; 57.1, 17345; 60.6, 16320; 62.6, 15814 |
| Plain, 100 KB, one core | after | 46.0, 21546; 55.2, 17898; 50.1, 19941; 60.3, 16579; 52.5, 17820; 52.7, 18287; 55.3, 18102; 56.5, 17671 |
| Plain, 100 KB, two cores | nginx | 64.3, 29243; 69.5, 27085; 67.1, 28420; 58.9, 32362; 64.5, 29552; 58.1, 33041 |
| Plain, 100 KB, two cores | before | 77.9, 24578; 87.1, 22669; 73.8, 26133; 68.9, 28372; 77.4, 25134; 74.3, 25899 |
| Plain, 100 KB, two cores | after | 66.6, 27023; 64.5, 29544; 55.0, 33400; 54.6, 33358; 62.1, 29871; 68.1, 28458 |
| Plain, 1 KB, two cores | nginx | 36.8, 52804; 27.4, 72102; 36.0, 55227; 35.4, 55762; 35.3, 54756; 32.1, 60633 |
| Plain, 1 KB, two cores | before | 31.5, 60315; 35.0, 55473; 32.8, 58954; 38.7, 48905; 41.7, 46789; 26.9, 71306 |
| Plain, 1 KB, two cores | after | 32.4, 59136; 32.9, 57727; 27.5, 70171; 36.7, 53371; 29.7, 65486; 35.3, 53312 |
| TLS, 16 KB, one core | nginx | 84.0, 11549; 73.8, 13559; 69.9, 14148; 62.7, 14790; 79.9, 12356; 55.5, 17787; 59.2, 16683; 72.5, 13683 |
| TLS, 16 KB, one core | before | 138.7, 7201; 83.2, 11866; 113.2, 8730; 103.6, 9553; 106.1, 9420; 82.2, 12144; 94.7, 10457; 89.2, 10731 |
| TLS, 16 KB, one core | after | 60.6, 16127; 66.9, 14928; 57.1, 17303; 60.1, 16431; 52.9, 18872; 51.5, 19225; 54.9, 18027; 49.3, 20070 |
| TLS, 100 KB, one core | nginx | 231.2, 4221; 168.7, 5917; 164.2, 5952; 167.9, 5925; 214.8, 4600; 249.6, 3957; 197.0, 5016; 220.2, 4524 |
| TLS, 100 KB, one core | before | 555.6, 1816; 641.7, 1571; 450.0, 2178; 536.5, 1862; 559.3, 1783; 628.9, 1608; 470.8, 2118; 580.6, 1701 |
| TLS, 100 KB, one core | after | 298.2, 3372; 256.5, 3891; 207.2, 4817; 201.8, 4899; 189.8, 5260; 212.2, 4609; 230.7, 4285; 270.9, 3654 |
| TLS, 1 MB, one core | nginx | 1701.4, 575; 2041.2, 483; 2357.1, 418; 1976.0, 499; 1996.0, 499; 2053.9, 480; 2836.7, 348 |
| TLS, 1 MB, one core | before | 5681.8, 175; 5600.0, 175; 6410.3, 156; 6047.9, 166; 5291.0, 189; 6149.1, 161; 5666.7, 179 |
| TLS, 1 MB, one core | after | 1938.6, 513; 2073.9, 485; 2127.7, 469; 1835.2, 533; 2188.8, 464; 2109.7, 473; 1694.6, 593 |
| TLS, 1 KB, two cores | nginx | 52.7, 34320; 38.4, 48748; 43.9, 42684; 41.8, 46281; 42.6, 43623; 46.3, 41034 |
| TLS, 1 KB, two cores | before | 42.2, 43947; 33.0, 53715; 40.8, 44913; 31.9, 56856; 38.4, 48535; 40.0, 47756 |
| TLS, 1 KB, two cores | after | 31.6, 54507; 33.2, 54501; 47.1, 37342; 33.1, 55722; 32.3, 57597; 36.1, 49675 |
| Plain, 1 KB, one core | before | 25.2, 39742; 28.9, 34542; 22.1, 44204; 34.4, 29004; 31.2, 31890; 25.3, 38367; 23.1, 43245; 23.4, 42151; 20.4, 48493; 27.6, 36079; 31.3, 31937; 23.4, 42340; 19.6, 50509; 34.2, 29329 |
| Plain, 1 KB, one core | after | 41.3, 24224; 31.7, 31324; 25.9, 38692; 25.5, 37939; 27.7, 35919; 22.5, 43727; 23.8, 41971; 27.3, 36235; 19.7, 50028; 29.7, 33460; 25.2, 39475; 21.4, 45979; 33.9, 29442; 19.6, 50023 |
