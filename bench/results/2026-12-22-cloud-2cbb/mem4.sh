#!/bin/bash
# mem4.sh BIN LABEL: 4-minute Connection: close run, RSS and accepted connections every 15 s
WRK=${WRK:-wrk}; OUT=${OUT:-.}
opens() { awk '$1=="Tcp:"{ if(!h){for(i=1;i<=NF;i++) if($i=="PassiveOpens") c=i; h=1} else print $c}' /proc/net/snmp; }
rss() { awk '/VmRSS/{print int($2/1024)}' /proc/$p/status; }
taskset -c 0-1 $1 run static2.conf 2>/dev/null & p=$!
sleep 1.5; o0=$(opens)
taskset -c 2,3 $WRK -t2 -c64 -H 'Connection: close' -d240s http://127.0.0.1:18080/1k.bin > $OUT/mem4-$2.wrk 2>&1 & w=$!
start=$SECONDS
for i in $(seq 1 16); do sleep $(( i*15 - (SECONDS-start) )); echo "$2 t=$((i*15))s conns=$(( $(opens)-o0 )) rssMB=$(rss)"; done
wait $w; for d in 10 60; do sleep $(( d==10 ? 10 : 50 )); echo "$2 idle+${d}s rssMB=$(rss)"; done
echo "$2 peakMB=$(awk '/VmHWM/{print int($2/1024)}' /proc/$p/status) $(grep -E 'requests in|Requests/sec|Socket errors' $OUT/mem4-$2.wrk | tr -s ' ' | tr '\n' ' ')"
kill $p; wait $p 2>/dev/null
