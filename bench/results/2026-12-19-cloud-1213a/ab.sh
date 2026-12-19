#!/bin/bash
# ab.sh BIN CONF URL SECS [wrk args...] -> "req/s cpu_us_per_req rss_mb"
bin=$1; conf=$2; url=$3; secs=$4; shift 4
W=/tmp/claude-0/-home-claude/ece68913-63df-5f0d-b2a7-a8f31f17a54d/scratchpad/wrk-src/wrk
taskset -c 0 $bin run $conf 2>/dev/null & pid=$!
sleep 1.5
t0=$(awk '{print $14+$15}' /proc/$pid/stat)
out=$(taskset -c 2,3 $W -t2 "$@" -d${secs}s "$url" 2>&1)
t1=$(awk '{print $14+$15}' /proc/$pid/stat)
rss=$(awk '/VmHWM/{print int($2/1024)}' /proc/$pid/status)
kill $pid; wait $pid 2>/dev/null
reqs=$(echo "$out" | awk '/requests in/{print $1}')
rps=$(echo "$out" | awk '/Requests\/sec/{print int($2)}')
cpu=$(( (t1-t0) * 10000 ))  # ticks(10ms) -> us
echo "$rps $(( cpu / (reqs>0?reqs:1) )) $rss"
