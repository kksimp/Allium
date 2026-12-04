#!/usr/bin/env bash
# Allium's benchmark harness (v1 spec section 7). From the repository root:
#
#   bench/run.sh                         every row it knows, every tool, 5 runs of 30 s each
#   bench/run.sh --rows 1,3 --tools nginx,haproxy
#   bench/run.sh --quick                 1 run of 5 s per tool: checks the harness, not a measurement
#   bench/run.sh --list                  the rows and their tools
#
# Each compared tool runs in Docker (images pinned in bench/versions.env) with host networking, pinned to the
# server cores; wrk and h2load run on the load cores. Raw output goes to bench/results/DATE-LABEL/, then
# bench/report/report.ail writes summary.md there (medians, spread, and which tool leads each row).
#
# Options: --runs N (5), --duration SECONDS (30), --warmup SECONDS (5), --label NAME (hostname), --out DIR.
# Cores: SERVER_CPUS, UPSTREAM_CPUS and LOAD_CPUS (taskset lists such as 0-1) override the default split.
# Needs Docker and Linux (WSL2 works); installs wrk and h2load with apt when they are missing.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
# shellcheck source=versions.env
. "$here/versions.env"

ALL_ROWS="1 2 3 4 5 9 10 11"
rows="$ALL_ROWS"; only_tools=""; runs=5; duration=30; warmup=5; label="$(hostname -s 2>/dev/null || hostname)"; out=""
die() { echo "bench: $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
    case "$1" in
        --rows) rows="${2//,/ }"; shift 2 ;;
        --tools) only_tools="${2//,/ }"; shift 2 ;;
        --runs) runs="$2"; shift 2 ;;
        --duration) duration="$2"; shift 2 ;;
        --warmup) warmup="$2"; shift 2 ;;
        --label) label="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --quick) runs=1; duration=5; warmup=1; shift ;;
        --list) list=1; shift ;;
        -h | --help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown option $1 (bench/run.sh --help)" ;;
    esac
done

# ---------------------------------------------------------------- rows
# Each row: the tools compared (v1 spec 7.2), the server setup it needs (kind), the load, and the metric.
row_tools() {
    case "$1" in
        1) echo "nginx h2o openlitespeed caddy allium" ;;
        2) echo "nginx h2o openlitespeed allium" ;;
        3) echo "haproxy nginx envoy traefik caddy allium" ;;
        4) echo "haproxy nginx h2o allium" ;;
        5) echo "h2o nginx envoy haproxy allium" ;;
        9) echo "varnish nginx allium" ;;
        10) echo "nginx h2o caddy allium" ;;
        11) echo "haproxy envoy nginx allium" ;;
        *) die "row $1 is not in the harness yet (rows: $ALL_ROWS)" ;;
    esac
}
row_kind() {
    case "$1" in 1 | 2) echo static ;; 3) echo proxy ;; 4 | 5) echo tls ;; 9) echo cache ;; 10) echo gzip ;; 11) echo balance ;; esac
}
row_title() {
    case "$1" in
        1) echo "1 KB static file, HTTP/1.1 keep-alive, 256 connections" ;;
        2) echo "100 MB static file, 16 connections" ;;
        3) echo "Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections" ;;
        4) echo "New TLS 1.3 connections (ECDSA P-256), one request each" ;;
        5) echo "HTTP/2 over TLS, 64 connections x 100 streams" ;;
        9) echo "Proxy cache hit, 1 KB object, 256 connections" ;;
        10) echo "On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections" ;;
        11) echo "Least-connections balancing across 8 upstreams, 256 connections" ;;
    esac
}
if [ -n "${list:-}" ]; then
    for r in $ALL_ROWS; do printf 'row %-3s %-70s %s\n' "$r" "$(row_title "$r")" "$(row_tools "$r")"; done
    exit 0
fi

# ---------------------------------------------------------------- cores
cpu_count() { # a taskset list such as 0-1,4 -> 3
    local n=0 part a b
    for part in ${1//,/ }; do
        if [[ "$part" == *-* ]]; then a="${part%-*}"; b="${part#*-}"; n=$((n + b - a + 1)); else n=$((n + 1)); fi
    done
    echo "$n"
}
ncpu="$(nproc)"
[ "$ncpu" -ge 4 ] || die "needs at least 4 cores (server, origin and load on separate cores); this host has $ncpu"
half=$((ncpu / 2))
SERVER_CPUS="${SERVER_CPUS:-0-$((half - 1))}"
UPSTREAM_CPUS="${UPSTREAM_CPUS:-$half}"
LOAD_CPUS_PROXY="${LOAD_CPUS:-$((half + 1))-$((ncpu - 1))}"
LOAD_CPUS_DIRECT="${LOAD_CPUS:-$half-$((ncpu - 1))}"
[ "$half" -lt "$((ncpu - 1))" ] || LOAD_CPUS_PROXY="${LOAD_CPUS:-$((ncpu - 1))}"
threads="$(cpu_count "$SERVER_CPUS")"

# ---------------------------------------------------------------- setup
command -v docker >/dev/null || die "needs Docker"
docker info >/dev/null 2>&1 || die "Docker is installed but not running"
need_apt=""
command -v wrk >/dev/null || need_apt="$need_apt wrk"
command -v h2load >/dev/null || need_apt="$need_apt nghttp2-client"
command -v curl >/dev/null || need_apt="$need_apt curl"
command -v openssl >/dev/null || need_apt="$need_apt openssl"
if [ -n "$need_apt" ]; then
    sudo_cmd=""; [ "$(id -u)" = 0 ] || sudo_cmd="sudo"
    echo "bench: installing$need_apt" >&2
    $sudo_cmd apt-get update -q >/dev/null && $sudo_cmd apt-get install -y -q $need_apt >/dev/null
fi

# Scratch space outside the repository (`ail test` copies the package directory).
work="${XDG_CACHE_HOME:-$HOME/.cache}/allium/bench"
mkdir -p "$work/www" "$work/tls" "$work/conf"
[ -s "$work/www/1k.bin" ] || head -c 1024 /dev/zero | tr '\0' 'a' > "$work/www/1k.bin"
[ -s "$work/www/100m.bin" ] || head -c 104857600 /dev/zero > "$work/www/100m.bin"
if [ ! -s "$work/www/page.html" ]; then
    # About 100 KB of ordinary-looking HTML, so gzip has a realistic ratio.
    awk 'BEGIN { srand(7); print "<!doctype html><html><head><title>bench</title></head><body>";
        split("server proxy request header cache route upstream client stream token config listener", w, " ");
        while (bytes < 102000) { line = "<p id=\"p" n++ "\">";
            for (i = 0; i < 14; i++) line = line w[int(rand() * 12) + 1] " " int(rand() * 1000) " ";
            line = line "</p>"; print line; bytes += length(line) + 1 }
        print "</body></html>" }' > "$work/www/page.html"
fi
chmod 644 "$work"/www/*
if [ ! -s "$work/tls/cert.pem" ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 -subj "/CN=localhost" \
        -keyout "$work/tls/key.pem" -out "$work/tls/cert.pem" 2>/dev/null
    cat "$work/tls/cert.pem" "$work/tls/key.pem" > "$work/tls/haproxy.pem"
    chmod 644 "$work"/tls/*
fi

h2o_image="allium-bench/h2o:${H2O_COMMIT:0:12}"
build_h2o() {
    docker image inspect "$h2o_image" >/dev/null 2>&1 && return 0
    echo "bench: building H2O ${H2O_COMMIT:0:12} (a few minutes, once)" >&2
    local ctx="$work/h2o-build"
    rm -rf "$ctx"; mkdir -p "$ctx"
    git clone -q "$H2O_REPO" "$ctx/h2o"
    git -C "$ctx/h2o" -c advice.detachedHead=false checkout -q "$H2O_COMMIT"
    cp "$here/images/h2o/Dockerfile" "$ctx/"
    docker build -q --network host -t "$h2o_image" "$ctx" >/dev/null
    rm -rf "$ctx"
}

# ---------------------------------------------------------------- servers
PREFIX=allium-bench
cleanup() { docker ps -aq --filter "name=$PREFIX-" | xargs -r docker rm -f >/dev/null 2>&1 || true; }
trap cleanup EXIT

# A config with @THREADS@ replaced by the server core count and @MAXCONN@ by the connections the open-file
# limit allows, in the scratch space.
conf() { sed "s/@THREADS@/$threads/g; s/@MAXCONN@/$((nofile / 2))/g" "$here/tools/$1" > "$work/conf/$(basename "$1")"; echo "$work/conf/$(basename "$1")"; }

# Open files per server: 200,000, or the most this host lets a container have.
nofile="$(ulimit -Hn)"; { [ "$nofile" = unlimited ] || [ "$nofile" -gt 200000 ]; } && nofile=200000

drun() { # NAME CPUS ARGS...: a detached container on the host network
    local name="$1" cpus="$2"; shift 2
    docker run -d --name "$PREFIX-$name" --network host --cpuset-cpus "$cpus" \
        --ulimit "nofile=$nofile:$nofile" -v "$work/www:/www:ro" -v "$work/tls:/tls:ro" "$@" >/dev/null
}

start_upstream() {
    drun upstream "$UPSTREAM_CPUS" -v "$here/tools/upstream/nginx.conf:/etc/nginx/nginx.conf:ro" "$UPSTREAM_IMAGE"
    wait_ready "http://127.0.0.1:9007/1k.bin" upstream
}

# Starts TOOL for row KIND; returns 3 when the tool has no setup for that kind.
start_tool() {
    local tool="$1" kind="$2" f
    case "$tool:$kind" in
        nginx:*)
            drun server "$SERVER_CPUS" -v "$here/tools/nginx:/etc/nginx/bench:ro" "$NGINX_IMAGE" \
                nginx -c "/etc/nginx/bench/$kind.conf" -g "daemon off;" ;;
        h2o:static | h2o:tls | h2o:gzip)
            build_h2o; f="$(conf "h2o/$kind.conf")"
            drun server "$SERVER_CPUS" -v "$f:/etc/h2o.conf:ro" "$h2o_image" -c /etc/h2o.conf ;;
        openlitespeed:static)
            f="$(conf openlitespeed/httpd_config.conf)"
            drun server "$SERVER_CPUS" -v "$f:/bench/httpd_config.conf:ro" \
                -v "$here/tools/openlitespeed/vhconf.conf:/bench/vhconf.conf:ro" --entrypoint sh "$OPENLITESPEED_IMAGE" -c '
                    c=/usr/local/lsws/conf; cp /bench/httpd_config.conf $c/; mkdir -p $c/vhosts/bench
                    cp /bench/vhconf.conf $c/vhosts/bench/; chown -R lsadm:lsadm $c
                    /usr/local/lsws/bin/lswsctrl start; exec sleep infinity' ;;
        caddy:static | caddy:proxy | caddy:gzip)
            drun server "$SERVER_CPUS" -e GOMAXPROCS="$threads" -v "$here/tools/caddy/$kind.Caddyfile:/etc/caddy/Caddyfile:ro" \
                "$CADDY_IMAGE" caddy run --config /etc/caddy/Caddyfile --adapter caddyfile ;;
        haproxy:proxy | haproxy:balance | haproxy:tls)
            f="$(conf "haproxy/$kind.cfg")"
            drun server "$SERVER_CPUS" -v "$f:/usr/local/etc/haproxy/haproxy.cfg:ro" "$HAPROXY_IMAGE" ;;
        envoy:proxy | envoy:balance | envoy:tls)
            drun server "$SERVER_CPUS" -v "$here/tools/envoy/$kind.yaml:/etc/envoy/bench.yaml:ro" "$ENVOY_IMAGE" \
                -c /etc/envoy/bench.yaml --concurrency "$threads" --log-level error ;;
        traefik:proxy)
            drun server "$SERVER_CPUS" -e GOMAXPROCS="$threads" -v "$here/tools/traefik/traefik.yml:/etc/traefik/traefik.yml:ro" \
                -v "$here/tools/traefik/dynamic.yml:/etc/traefik/dynamic.yml:ro" "$TRAEFIK_IMAGE" ;;
        varnish:cache)
            drun server "$SERVER_CPUS" -v "$here/tools/varnish/default.vcl:/etc/varnish/default.vcl:ro" \
                "$VARNISH_IMAGE" varnishd -F -n /tmp/varnishd -f /etc/varnish/default.vcl -a :8080 -s malloc,256m -p thread_pools="$threads" ;;
        allium:*)
            # Allium joins a row once the milestone that builds its feature lands (v1 spec section 6).
            local bin="$root/.build/allium" cf="$here/tools/allium/$kind.conf"
            if [ ! -x "$bin" ]; then
                # Build it once from this checkout, as tools/test.sh would.
                local ail
                ail="$("$root/tools/ail.sh" --path)" && mkdir -p "$root/.build" && (cd "$root" && "$ail" build . -o .build/allium) >&2 \
                    || { skip_reason="could not build .build/allium"; return 3; }
            fi
            [ -f "$cf" ] || { skip_reason="no Allium config for $kind rows yet"; return 3; }
            docker run -d --name "$PREFIX-server" --network host --cpuset-cpus "$SERVER_CPUS" --ulimit "nofile=$nofile:$nofile" \
                -v "$work/www:/www:ro" -v "$work/tls:/tls:ro" -v "$bin:/allium:ro" -v "$cf:/allium.conf:ro" \
                ubuntu:24.04 /allium run /allium.conf >/dev/null ;;
        *) skip_reason="no $tool setup for $kind rows"; return 3 ;;
    esac
}

stop_server() { docker rm -f "$PREFIX-server" >/dev/null 2>&1 || true; sleep 1; }

wait_ready() { # URL NAME: wait up to 30 s for a 200
    local i code
    for i in $(seq 1 60); do
        code="$(curl -sk -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true)"
        [ "$code" = 200 ] && return 0
        sleep 0.5
    done
    echo "bench: $2 did not answer 200 at $1 (last: $code)" >&2
    docker logs --tail 20 "$PREFIX-server" 2>&1 | sed 's/^/    /' >&2 || true
    return 1
}

# ---------------------------------------------------------------- load
row_url() {
    case "$1" in
        2) echo "http://127.0.0.1:8080/100m.bin" ;;
        4 | 5) echo "https://127.0.0.1:8443/1k.bin" ;;
        10) echo "http://127.0.0.1:8080/page.html" ;;
        *) echo "http://127.0.0.1:8080/1k.bin" ;;
    esac
}

# Checks the response is the one the row means (status, size, encoding, cache); prints why not.
check_response() {
    local row="$1" url="$2" h
    case "$row" in
        10) h="$(curl -sk -D - -o /dev/null -H 'Accept-Encoding: gzip' "$url")" ;;
        *) h="$(curl -sk -D - -o /dev/null "$url")" ;;
    esac
    printf '%s\n' "$h" | tr -d '\r' > "$work/headers.tmp"
    case "$row" in
        10) grep -qi '^content-encoding: gzip' "$work/headers.tmp" || echo "response is not gzip-encoded" ;;
        9) curl -sk -D - -o /dev/null "$url" | tr -d '\r' | grep -qiE '^x-cache: HIT|^x-varnish: [0-9]+ [0-9]+' || echo "second request was not a cache hit" ;;
    esac
}

# Runs the row's load for SECONDS, writing the tool's output to FILE.
cpu_list() { # a taskset list such as 0-1,4 -> 0 1 4
    local part
    for part in ${1//,/ }; do
        if [[ "$part" == *-* ]]; then seq "${part%-*}" "${part#*-}"; else echo "$part"; fi
    done | tr '\n' ' '
}

# How busy the cores in LIST were between two /proc/stat snapshots: "MEAN% MAX%" (busy = not idle, not iowait).
cpu_busy() {
    awk -v want=" $(cpu_list "$3") " '
        FNR == 1 { f++ }
        /^cpu[0-9]/ { c = substr($1, 4); if (index(want, " " c " ") == 0) next
            t = 0; for (i = 2; i <= NF; i++) t += $i; idle = $5 + $6
            if (f == 1) { t0[c] = t; i0[c] = idle } else { dt = t - t0[c]; b = dt > 0 ? 100 * (dt - (idle - i0[c])) / dt : 0
                sum += b; n++; if (b > max) max = b } }
        END { if (n) printf "%.0f%% %.0f%%\n", sum / n, max }' "$1" "$2"
}

load() {
    local row="$1" secs="$2" file="$3" url cpus n
    url="$(row_url "$row")"
    case "$(row_kind "$row")" in proxy | balance | cache) cpus="$LOAD_CPUS_PROXY" ;; *) cpus="$LOAD_CPUS_DIRECT" ;; esac
    n="$(cpu_count "$cpus")"
    grep '^cpu[0-9]' /proc/stat > "$work/stat.0"
    run_load "$row" "$secs" "$file" "$url" "$cpus" "$n"
    grep '^cpu[0-9]' /proc/stat > "$work/stat.1"
    if [ "$file" != /dev/null ]; then
        # The core use the report checks: a load generator near its limit makes the run invalid (v1 spec 7.3).
        echo "server_cpu_busy: $(cpu_busy "$work/stat.0" "$work/stat.1" "$SERVER_CPUS")" >> "$file"
        echo "load_cpu_busy: $(cpu_busy "$work/stat.0" "$work/stat.1" "$cpus")" >> "$file"
    fi
}

run_load() {
    local row="$1" secs="$2" file="$3" url="$4" cpus="$5" n="$6"
    case "$row" in
        2) taskset -c "$cpus" wrk -t "$n" -c 16 -d "${secs}s" --timeout 10s --latency "$url" > "$file" 2>&1 ;;
        4) taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency -H 'Connection: close' "$url" > "$file" 2>&1 ;;
        5)
            taskset -c "$cpus" h2load -t "$n" -c 64 -m 100 -D "$secs" --log-file "$work/h2load.log" "$url" > "$file" 2>&1
            # h2load prints no percentiles; its log has each request's time in microseconds (third column).
            awk '{ print $3 }' "$work/h2load.log" | sort -n | awk '{ v[NR] = $1 } END { if (NR) { i = int(NR * 0.99); if (i < 1) i = 1; printf "p99_us: %d\n", v[i] } }' >> "$file"
            rm -f "$work/h2load.log" ;;
        10) taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency -H 'Accept-Encoding: gzip' "$url" > "$file" 2>&1 ;;
        *) taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency "$url" > "$file" 2>&1 ;;
    esac
}

# ---------------------------------------------------------------- run
day="$(date -u +%F)"
out="${out:-$here/results/$day-$label}"
mkdir -p "$out"
{
    echo "date: $(date -u +%FT%TZ)"
    echo "label: $label"
    echo "host: $(uname -srm)"
    echo "cpu: $(awk -F': ' '/model name/ { print $2; exit }' /proc/cpuinfo)"
    echo "cores: $ncpu"
    echo "memory_kb: $(awk '/MemTotal/ { print $2 }' /proc/meminfo)"
    echo "server_cpus: $SERVER_CPUS"
    echo "upstream_cpus: $UPSTREAM_CPUS"
    echo "load_cpus: $LOAD_CPUS_DIRECT (proxy rows: $LOAD_CPUS_PROXY)"
    echo "runs: $runs x ${duration}s after ${warmup}s warm-up"
    echo "wrk: $(wrk -v 2>&1 | head -n 1)"
    echo "h2load: $(h2load --version 2>&1 | head -n 1)"
    echo "allium: $(git -C "$root" rev-parse --short HEAD)"
    grep -E '^[A-Z_]+=' "$here/versions.env" | sed 's/=/: /'
} > "$out/meta.txt"

for row in $rows; do
    kind="$(row_kind "$row")"
    url="$(row_url "$row")"
    echo "== row $row: $(row_title "$row")" >&2
    mkdir -p "$out/row$row"
    row_title "$row" > "$out/row$row/title.txt"
    case "$kind" in
        proxy | balance | cache)
            if ! start_upstream; then
                echo "   row $row: the origin did not start; row skipped" >&2
                docker rm -f "$PREFIX-upstream" >/dev/null 2>&1 || true; continue
            fi ;;
    esac
    for tool in $(row_tools "$row"); do
        [ -z "$only_tools" ] || [[ " $only_tools " == *" $tool "* ]] || continue
        dir="$out/row$row/$tool"
        rm -rf "$dir"; mkdir -p "$dir"
        skip_reason=""
        if ! start_tool "$tool" "$kind"; then
            echo "skipped: ${skip_reason:-could not start}" > "$dir/status.txt"; echo "   $tool: skipped (${skip_reason:-could not start})" >&2
            stop_server; continue
        fi
        if ! wait_ready "$url" "$tool"; then
            echo "failed: did not start (see log.txt)" > "$dir/status.txt"
            docker logs "$PREFIX-server" > "$dir/log.txt" 2>&1 || true
            stop_server; continue
        fi
        why="$(check_response "$row" "$url")"; mv "$work/headers.tmp" "$dir/headers.txt" 2>/dev/null || true
        if [ -n "$why" ]; then
            echo "invalid: $why" > "$dir/status.txt"; echo "   $tool: invalid ($why)" >&2
            stop_server; continue
        fi
        load "$row" "$warmup" /dev/null
        for i in $(seq 1 "$runs"); do load "$row" "$duration" "$dir/run$i.txt"; done
        echo "ok" > "$dir/status.txt"
        docker image inspect --format '{{index .RepoDigests 0}}' "$(docker inspect --format '{{.Config.Image}}' "$PREFIX-server")" > "$dir/image.txt" 2>/dev/null || true
        echo "   $tool: done" >&2
        stop_server
    done
    docker rm -f "$PREFIX-upstream" >/dev/null 2>&1 || true
done

echo "bench: raw results in $out" >&2
if ail="$("$root/tools/ail.sh" --path 2>/dev/null)"; then
    "$ail" run "$here/report/report.ail" "$out" && echo "bench: summary in $out/summary.md" >&2
else
    echo "bench: no AIL toolchain, so no summary; run: \$(tools/ail.sh --path) run bench/report/report.ail $out" >&2
fi
