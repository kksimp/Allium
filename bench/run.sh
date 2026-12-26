#!/usr/bin/env bash
# Allium's benchmark harness (v1 spec section 7). From the repository root:
#
#   bench/run.sh                         every row it knows, every tool, 5 runs of 30 s each
#   bench/run.sh --rows 1,3 --tools nginx,haproxy
#   bench/run.sh --quick                 1 run of 5 s per tool: checks the harness, not a measurement
#   bench/run.sh --gate                  the gate: 15 runs of 30 s after a 10 s warm-up (docs/benchmarks.md)
#   bench/run.sh --list                  the rows and their tools
#
# Each compared tool runs in Docker (images pinned in bench/versions.env) with host networking, pinned to the
# server cores; wrk and h2load run on the load cores. Raw output goes to bench/results/DATE-LABEL/, then
# bench/report/report.ail writes summary.md there (medians, spread, and which tool leads each row).
#
# Rows 16 to 18 put a mock model and tool server (tests/e2e/model.ail) behind each AI gateway and load it with
# bench/aiload (streams and MCP calls) or wrk (row 17). No real model is ever called.
#
# Options: --runs N (5), --duration SECONDS (30), --warmup SECONDS (5), --label NAME (hostname), --out DIR.
# Cores: SERVER_CPUS, UPSTREAM_CPUS and LOAD_CPUS (taskset lists such as 0-1) override the default split.
# Needs Docker and Linux (WSL2 works); installs wrk and h2load with apt when they are missing.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
# shellcheck source=versions.env
. "$here/versions.env"

ALL_ROWS="1 2 3 4 5 8 9 10 11 16 17 18"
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
        --gate) runs=15; duration=30; warmup=10; shift ;;
        --list) list=1; shift ;;
        -h | --help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
        # OpenLiteSpeed (v1 spec 7.2) joins when its HTTP/3 listener has a setup here.
        8) echo "h2o nginx caddy allium" ;;
        9) echo "varnish nginx allium" ;;
        10) echo "nginx h2o caddy allium" ;;
        11) echo "haproxy envoy nginx allium" ;;
        # `direct` is the mock model with no gateway: the baseline that rows 16 and 18 subtract.
        16) echo "direct litellm envoy-ai kong allium" ;;
        17) echo "litellm kong allium" ;;
        18) echo "direct agentgateway allium" ;;
        *) die "row $1 is not in the harness yet (rows: $ALL_ROWS)" ;;
    esac
}
row_kind() {
    case "$1" in 1 | 2) echo static ;; 3) echo proxy ;; 4 | 5) echo tls ;; 8) echo quic ;; 9) echo cache ;; 10) echo gzip ;; 11) echo balance ;; 16) echo llm ;; 17) echo tokens ;; 18) echo mcp ;; esac
}
row_title() {
    case "$1" in
        1) echo "1 KB static file, HTTP/1.1 keep-alive, 256 connections" ;;
        2) echo "100 MB static file, 16 connections" ;;
        3) echo "Reverse proxy to a minimal upstream, HTTP/1.1, 256 connections" ;;
        4) echo "New TLS 1.3 connections (ECDSA P-256), one request each" ;;
        5) echo "HTTP/2 over TLS, 64 connections x 100 streams" ;;
        8) echo "HTTP/3 over QUIC, 64 connections x 100 streams" ;;
        9) echo "Proxy cache hit, 1 KB object, 256 connections" ;;
        10) echo "On-the-fly gzip (level 6) of a 100 KB HTML file, 256 connections" ;;
        11) echo "Least-connections balancing across 8 upstreams, 256 connections" ;;
        16) echo "LLM token streams, 1,000 concurrent streams of 64 tokens, 20 ms apart" ;;
        17) echo "Token rate limiting per API key, 10,000 keys, 256 connections" ;;
        18) echo "MCP gateway, tool calls in 256 sessions" ;;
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

# Row 8's load tool: h2load with HTTP/3, built once from the release tarballs (bench/images/h2load-h3).
h3load_image="allium-bench/h2load-h3:$H2LOAD_NGHTTP2-$H2LOAD_NGTCP2"
build_h3load() {
    docker image inspect "$h3load_image" >/dev/null 2>&1 && return 0
    echo "bench: building h2load with HTTP/3 (a few minutes, once)" >&2
    local ctx="$work/h2load-build"
    rm -rf "$ctx"; mkdir -p "$ctx/src"
    curl -fsSL -o "$ctx/src/openssl.tar.gz" "https://github.com/openssl/openssl/releases/download/openssl-$H2LOAD_OPENSSL/openssl-$H2LOAD_OPENSSL.tar.gz"
    curl -fsSL -o "$ctx/src/nghttp3.tar.xz" "https://github.com/ngtcp2/nghttp3/releases/download/v$H2LOAD_NGHTTP3/nghttp3-$H2LOAD_NGHTTP3.tar.xz"
    curl -fsSL -o "$ctx/src/ngtcp2.tar.xz" "https://github.com/ngtcp2/ngtcp2/releases/download/v$H2LOAD_NGTCP2/ngtcp2-$H2LOAD_NGTCP2.tar.xz"
    curl -fsSL -o "$ctx/src/nghttp2.tar.xz" "https://github.com/nghttp2/nghttp2/releases/download/v$H2LOAD_NGHTTP2/nghttp2-$H2LOAD_NGHTTP2.tar.xz"
    cp "$here/images/h2load-h3/Dockerfile" "$ctx/"
    docker build -q --network host -t "$h3load_image" "$ctx" >/dev/null
    rm -rf "$ctx"
}

# ---------------------------------------------------------------- servers
PREFIX=allium-bench
cleanup() { docker ps -aq --filter "name=$PREFIX-" | xargs -r docker rm -f >/dev/null 2>&1 || true; }
trap cleanup EXIT

# A config with @THREADS@ replaced by the server core count and @MAXCONN@ by the connections the open-file
# limit allows, in the scratch space.
conf() { sed "s/@THREADS@/$threads/g; s/@MAXCONN@/$((nofile / 2))/g" "$here/tools/$1" > "$work/conf/${1//\//-}"; echo "$work/conf/${1//\//-}"; }

# Open files per server: 200,000, or the most this host lets a container have.
nofile="$(ulimit -Hn)"; { [ "$nofile" = unlimited ] || [ "$nofile" -gt 200000 ]; } && nofile=200000
ulimit -n "$nofile" 2>/dev/null || true  # the load tools hold up to 1,000 connections

drun() { # NAME CPUS ARGS...: a detached container on the host network
    local name="$1" cpus="$2"; shift 2
    docker run -d --name "$PREFIX-$name" --network host --cpuset-cpus "$cpus" \
        --ulimit "nofile=$nofile:$nofile" -v "$work/www:/www:ro" -v "$work/tls:/tls:ro" "$@" >/dev/null
}

start_upstream() {
    drun upstream "$UPSTREAM_CPUS" -v "$here/tools/upstream/nginx.conf:/etc/nginx/nginx.conf:ro" "$UPSTREAM_IMAGE"
    wait_ready "http://127.0.0.1:9007/1k.bin" upstream
}

# Builds an AIL program of this checkout once, as tools/test.sh would: ail_bin NAME SOURCE prints .build/NAME.
ail_bin() {
    local bin="$root/.build/$1" ail
    if [ ! -x "$bin" ] || [ -n "$(find "$root" -path "$root/.build" -prune -o \( -name '*.ail' -o -name .ail-version \) -newer "$bin" -print -quit)" ]; then
        ail="$("$root/tools/ail.sh" --path)" && mkdir -p "$root/.build" && (cd "$root" && "$ail" build "$2" -o ".build/$1") >&2 || return 1
    fi
    echo "$bin"
}

# The origin of the AI rows: the mock model and tool server, on the origin cores. Row 16 sends each token
# 20 ms after the last, as a busy model would; the other rows answer at once.
start_model() {
    local bin delay=0
    bin="$(ail_bin model tests/e2e/model.ail)" || { echo "bench: could not build the mock model" >&2; return 1; }
    [ "$1" = llm ] && delay=20
    docker run -d --name "$PREFIX-upstream" --network host --cpuset-cpus "$UPSTREAM_CPUS" --ulimit "nofile=$nofile:$nofile" \
        -v "$bin:/model:ro" ubuntu:24.04 /model mock 0.0.0.0:9100 "$delay" 64 >/dev/null
    wait_ready "http://127.0.0.1:9100/load" "the mock model"
}

# Starts TOOL for row KIND; returns 3 when the tool has no setup for that kind.
start_tool() {
    local tool="$1" kind="$2" f
    case "$tool:$kind" in
        nginx:*)
            drun server "$SERVER_CPUS" -v "$here/tools/nginx:/etc/nginx/bench:ro" "$NGINX_IMAGE" \
                nginx -c "/etc/nginx/bench/$kind.conf" -g "daemon off;" ;;
        h2o:static | h2o:tls | h2o:gzip | h2o:quic)
            build_h2o; f="$(conf "h2o/$kind.conf")"
            drun server "$SERVER_CPUS" -v "$f:/etc/h2o.conf:ro" "$h2o_image" -c /etc/h2o.conf ;;
        openlitespeed:static)
            f="$(conf openlitespeed/httpd_config.conf)"
            drun server "$SERVER_CPUS" -v "$f:/bench/httpd_config.conf:ro" \
                -v "$here/tools/openlitespeed/vhconf.conf:/bench/vhconf.conf:ro" --entrypoint sh "$OPENLITESPEED_IMAGE" -c '
                    c=/usr/local/lsws/conf; cp /bench/httpd_config.conf $c/; mkdir -p $c/vhosts/bench
                    cp /bench/vhconf.conf $c/vhosts/bench/; chown -R lsadm:lsadm $c
                    /usr/local/lsws/bin/lswsctrl start; exec sleep infinity' ;;
        caddy:static | caddy:proxy | caddy:gzip | caddy:quic)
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
        direct:llm | direct:mcp)
            # No gateway: the load goes straight to the mock model (row_url), for the baseline.
            drun server "$SERVER_CPUS" ubuntu:24.04 sleep infinity ;;
        litellm:llm)
            # LiteLLM will not start without a master key; the row's requests send it.
            drun server "$SERVER_CPUS" -v "$here/tools/litellm/llm.yaml:/bench.yaml:ro" -e LITELLM_MASTER_KEY=sk-bench-key-00000 \
                --entrypoint litellm "$LITELLM_IMAGE" \
                --config /bench.yaml --host 127.0.0.1 --port 8080 --num_workers "$threads" ;;
        litellm:tokens)
            # LiteLLM keeps per-key limits in PostgreSQL; litellm_keys adds the 10,000 keys once it answers.
            docker run -d --name "$PREFIX-db" --network host --cpuset-cpus "$UPSTREAM_CPUS" -e POSTGRES_PASSWORD=bench \
                -e POSTGRES_DB=litellm "$POSTGRES_IMAGE" >/dev/null
            drun server "$SERVER_CPUS" -v "$here/tools/litellm/tokens.yaml:/bench.yaml:ro" \
                -e DATABASE_URL=postgresql://postgres:bench@127.0.0.1:5432/litellm -e LITELLM_MASTER_KEY=sk-bench-master-key \
                --entrypoint litellm "$LITELLM_IMAGE" --config /bench.yaml --host 127.0.0.1 --port 8080 --num_workers "$threads" ;;
        kong:llm)
            kong_env; drun server "$SERVER_CPUS" -v "$here/tools/kong/llm.yaml:/kong.yaml:ro" "${KONG_ENV[@]}" "$KONG_IMAGE" ;;
        kong:tokens)
            # Kong counts tokens per consumer only with its Enterprise plugin (ai-rate-limiting-advanced), which
            # needs a licence; the harness never asks for one.
            [ -n "${KONG_LICENSE_DATA:-}" ] || { skip_reason="Kong's token limit is an Enterprise plugin; set KONG_LICENSE_DATA to include it"; return 3; }
            kong_tokens_conf; kong_env
            drun server "$SERVER_CPUS" -v "$work/conf/kong-tokens.yaml:/kong.yaml:ro" "${KONG_ENV[@]}" \
                -e KONG_LICENSE_DATA "$KONG_ENTERPRISE_IMAGE" ;;
        envoy-ai:llm)
            drun server "$SERVER_CPUS" -v "$here/tools/envoy-ai/llm.yaml:/bench.yaml:ro" "$ENVOY_AI_IMAGE" run /bench.yaml ;;
        agentgateway:mcp)
            drun server "$SERVER_CPUS" -v "$here/tools/agentgateway/mcp.yaml:/bench.yaml:ro" "$AGENTGATEWAY_IMAGE" -f /bench.yaml ;;
        allium:*)
            # One config per row kind in bench/tools/allium/, with the same placeholders as the others.
            local bin cf
            bin="$(ail_bin allium .)" || { skip_reason="could not build .build/allium"; return 3; }
            [ -f "$here/tools/allium/$kind.conf" ] || { skip_reason="no Allium config for $kind rows"; return 3; }
            cf="$(conf "allium/$kind.conf")"
            docker run -d --name "$PREFIX-server" --network host --cpuset-cpus "$SERVER_CPUS" --ulimit "nofile=$nofile:$nofile" \
                -v "$work/www:/www:ro" -v "$work/tls:/tls:ro" -v "$bin:/allium:ro" -v "$cf:/allium.conf:ro" \
                ubuntu:24.04 /allium run /allium.conf >/dev/null ;;
        *) skip_reason="no $tool setup for $kind rows"; return 3 ;;
    esac
}

stop_server() { docker rm -f "$PREFIX-server" "$PREFIX-db" >/dev/null 2>&1 || true; sleep 1; }

# Kong in DB-less mode: one listener on the server cores, no access log, no admin API.
kong_env() {
    KONG_ENV=(-e KONG_DATABASE=off -e KONG_DECLARATIVE_CONFIG=/kong.yaml -e KONG_PROXY_ACCESS_LOG=off -e KONG_ADMIN_LISTEN=off
        -e "KONG_NGINX_WORKER_PROCESSES=$threads" -e "KONG_NGINX_MAIN_WORKER_RLIMIT_NOFILE=$nofile"
        -e "KONG_PROXY_LISTEN=0.0.0.0:8080 reuseport backlog=65535")
}

# Row 17 for Kong: the row's 10,000 keys as consumers, each with a token limit no key reaches.
kong_tokens_conf() {
    local f="$work/conf/kong-tokens.yaml" i
    { cat "$here/tools/kong/tokens.yaml"; echo "consumers:"
      for i in $(seq 0 9999); do printf '  - username: k%d\n    keyauth_credentials:\n      - key: "Bearer sk-bench-key-%05d"\n' "$i" "$i"; done
    } > "$f"
}

# Row 17 for LiteLLM: the 10,000 keys, each with a token limit no key reaches.
litellm_keys() {
    # The first key alone, so that a refusal is shown rather than counted.
    local code
    code="$(curl -s -o "$work/key.tmp" -w '%{http_code}' -X POST http://127.0.0.1:8080/key/generate \
        -H 'Authorization: Bearer sk-bench-master-key' -H 'Content-Type: application/json' \
        -d '{"key": "sk-bench-key-00000", "tpm_limit": 1000000000, "models": ["mock"]}')"
    if [ "$code" != 200 ]; then
        echo "bench: LiteLLM refused the first row key ($code): $(head -c 400 "$work/key.tmp")" >&2
        return 0
    fi
    # LiteLLM wants virtual keys of 16 characters or more: sk-bench-key-00001 and on.
    seq -f '%05g' 1 9999 | xargs -P 16 -I{} curl -sf -o /dev/null -X POST http://127.0.0.1:8080/key/generate \
        -H 'Authorization: Bearer sk-bench-master-key' -H 'Content-Type: application/json' \
        -d '{"key": "sk-bench-key-{}", "tpm_limit": 1000000000, "models": ["mock"]}' \
        || echo "bench: LiteLLM refused some of the row's keys; their requests will fail and count as errors" >&2
}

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
        4 | 5 | 8) echo "https://127.0.0.1:8443/1k.bin" ;;
        10) echo "http://127.0.0.1:8080/page.html" ;;
        16 | 17) echo "http://127.0.0.1:8080/v1/chat/completions" ;;
        18) echo "http://127.0.0.1:8080/mcp" ;;
        *) echo "http://127.0.0.1:8080/1k.bin" ;;
    esac
}

# The row's URL for TOOL: the baseline (`direct`) skips the gateway and asks the mock model itself.
tool_url() {
    if [ "$2" = direct ]; then echo "${3/:8080/:9100}"; else echo "$3"; fi
}

# The AI rows' readiness check, which is also their response check: a whole chat reply (rows 16 and 17), a
# streamed one whose events arrive (16), or an MCP `initialize` (18). Waits up to 60 s for the first; prints
# why the reply is not the row's.
AI_CHAT='{"model":"mock","max_tokens":8,"messages":[{"role":"user","content":"Hello"}]}'
AI_STREAM='{"model":"mock","stream":true,"max_tokens":8,"messages":[{"role":"user","content":"Hello"}]}'
AI_INIT='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bench","version":"1"}}}'
ai_post() { # URL BODY [KEY]: the status code; the body goes to $work/body.tmp and the head to $work/headers.tmp
    curl -s -m 10 -o "$work/body.tmp" -D "$work/headers.tmp" -w '%{http_code}' -X POST "$1" -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' -H "Authorization: Bearer ${3:-sk-bench-key-00000}" -d "$2" 2>/dev/null || true
}
ai_ready() { # ROW URL [KEY [SECONDS]]: waits up to SECONDS (60) for a 200
    local body="$AI_CHAT" i code=""
    [ "$1" = 18 ] && body="$AI_INIT"
    for i in $(seq 1 $((${4:-60} * 2))); do
        code="$(ai_post "$2" "$body" "${3:-}")"
        [ "$code" = 200 ] && return 0
        sleep 0.5
    done
    echo "bench: no 200 from $2 (last: $code)" >&2
    docker logs --tail 20 "$PREFIX-server" 2>&1 | sed 's/^/    /' >&2 || true
    return 1
}
ai_check() { # ROW URL
    case "$1" in
        16) [ "$(ai_post "$2" "$AI_STREAM")" = 200 ] && grep -q '^data: ' "$work/body.tmp" || echo "the streamed reply has no events" ;;
        17) [ "$(ai_post "$2" "$AI_CHAT")" = 200 ] && grep -q '"choices"' "$work/body.tmp" || echo "no chat reply" ;;
        18) [ "$(ai_post "$2" "$AI_INIT")" = 200 ] && grep -q '"result"' "$work/body.tmp" || echo "no MCP initialize result" ;;
    esac
    tr -d '\r' < "$work/headers.tmp" > "$work/headers.ok" 2>/dev/null; mv "$work/headers.ok" "$work/headers.tmp" 2>/dev/null || true
}

tool_ready() { # ROW KIND URL TOOL
    case "$4:$2" in
        # Its row keys are added once it answers, so until then only the master key gets in.
        # It also sets up its database first (over 200 migrations), which takes minutes.
        litellm:tokens) ai_ready "$1" "$3" sk-bench-master-key 600 ;;
        *:llm | *:tokens | *:mcp) ai_ready "$1" "$3" ;;
        *) wait_ready "$3" "$4" ;;
    esac
}
tool_check() { # ROW KIND URL
    case "$2" in llm | tokens | mcp) ai_check "$1" "$3" ;; *) check_response "$1" "$3" ;; esac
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
        # nginx says X-Cache (its config adds it), Varnish two request ids, Allium Cache-Status (RFC 9211).
        # Row 8: 100 requests over QUIC must all succeed as HTTP/3; curl above only saw the TCP side.
        8) docker run --rm --network host "$h3load_image" --alpn-list=h3 -n 100 -c 1 "$url" > "$work/body.tmp" 2>&1
           grep -q 'Application protocol: h3' "$work/body.tmp" && grep -q ' 100 succeeded' "$work/body.tmp" || echo "no HTTP/3 replies over QUIC" ;;
        9) curl -sk -D - -o /dev/null "$url" | tr -d '\r' | grep -qiE '^x-cache: HIT|^x-varnish: [0-9]+ [0-9]+|^cache-status: allium; hit' || echo "second request was not a cache hit" ;;
    esac
}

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

# Runs the row's load on URL for SECONDS, writing the tool's output to FILE.
load() {
    local row="$1" secs="$2" file="$3" url="$4" cpus n
    case "$(row_kind "$row")" in proxy | balance | cache | llm | tokens | mcp) cpus="$LOAD_CPUS_PROXY" ;; *) cpus="$LOAD_CPUS_DIRECT" ;; esac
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

# A load tool that is still running a minute after its time is stopped, and the run counts an error: a server
# that leaves requests unanswered (h2load waits for every stream it opened) must not stall the whole bench.
run_load() {
    local code=0
    load_cmd "$@" || code=$?
    if [ "$code" = 124 ] || [ "$code" = 137 ]; then
        echo "bench: the load tool did not finish within $(($2 + 60)) s; stopped" >&2
        rm -f "$work/h2load.log"; docker rm -f "$PREFIX-load" >/dev/null 2>&1 || true
        [ "$3" = /dev/null ] || echo "errors: 1" >> "$3"
    fi
    return 0
}
load_cmd() {
    local row="$1" secs="$2" file="$3" url="$4" cpus="$5" n="$6"
    local cap=(timeout -k 10 $((secs + 60)))
    case "$row" in
        2) "${cap[@]}" taskset -c "$cpus" wrk -t "$n" -c 16 -d "${secs}s" --timeout 10s --latency "$url" > "$file" 2>&1 ;;
        4) "${cap[@]}" taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency -H 'Connection: close' "$url" > "$file" 2>&1 ;;
        5)
            "${cap[@]}" taskset -c "$cpus" h2load -t "$n" -c 64 -m 100 -D "$secs" --log-file "$work/h2load.log" "$url" > "$file" 2>&1 || return $?
            # h2load prints no percentiles; its log has each request's time in microseconds (third column).
            awk '{ print $3 }' "$work/h2load.log" | sort -n | awk '{ v[NR] = $1 } END { if (NR) { i = int(NR * 0.99); if (i < 1) i = 1; printf "p99_us: %d\n", v[i] } }' >> "$file"
            rm -f "$work/h2load.log" ;;
        8)
            # The same load as row 5 over HTTP/3, from the h2load image; its log has the same columns.
            "${cap[@]}" docker run --rm --name "$PREFIX-load" --network host --cpuset-cpus "$cpus" -v "$work:/work" \
                "$h3load_image" --alpn-list=h3 -t "$n" -c 64 -m 100 -D "$secs" --log-file /work/h2load.log "$url" > "$file" 2>&1 || return $?
            awk '{ print $3 }' "$work/h2load.log" | sort -n | awk '{ v[NR] = $1 } END { if (NR) { i = int(NR * 0.99); if (i < 1) i = 1; printf "p99_us: %d\n", v[i] } }' >> "$file"
            rm -f "$work/h2load.log" ;;
        10) "${cap[@]}" taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency -H 'Accept-Encoding: gzip' "$url" > "$file" 2>&1 ;;
        16) "${cap[@]}" taskset -c "$cpus" "$aiload" stream "$url" 1000 "$secs" 64 > "$file" 2>&1 ;;
        17) "${cap[@]}" taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency -s "$here/tools/wrk/keys.lua" "$url" > "$file" 2>&1 ;;
        18) "${cap[@]}" taskset -c "$cpus" "$aiload" mcp "$url" 256 "$secs" > "$file" 2>&1 ;;
        *) "${cap[@]}" taskset -c "$cpus" wrk -t "$n" -c 256 -d "${secs}s" --timeout 10s --latency "$url" > "$file" 2>&1 ;;
    esac
}

# ---------------------------------------------------------------- run
aiload=""
if [[ " $rows " == *" 8 "* ]]; then build_h3load || die "could not build h2load with HTTP/3"; fi
if [[ " $rows " == *" 16 "* || " $rows " == *" 18 "* ]]; then
    aiload="$(ail_bin aiload bench/aiload/aiload.ail)" || die "could not build bench/aiload"
fi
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
    [[ " $rows " != *" 8 "* ]] || echo "h2load_h3: $(docker run --rm "$h3load_image" --version 2>&1 | head -n 1) (ngtcp2 $H2LOAD_NGTCP2, nghttp3 $H2LOAD_NGHTTP3, OpenSSL $H2LOAD_OPENSSL)"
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
        proxy | balance | cache) origin=start_upstream ;;
        llm | tokens | mcp) origin="start_model $kind" ;;
        *) origin="" ;;
    esac
    if [ -n "$origin" ] && ! $origin; then
        echo "   row $row: the origin did not start; row skipped" >&2
        docker rm -f "$PREFIX-upstream" >/dev/null 2>&1 || true; continue
    fi
    for tool in $(row_tools "$row"); do
        [ -z "$only_tools" ] || [[ " $only_tools " == *" $tool "* ]] || continue
        dir="$out/row$row/$tool"
        rm -rf "$dir"; mkdir -p "$dir"
        skip_reason=""
        if ! start_tool "$tool" "$kind"; then
            echo "skipped: ${skip_reason:-could not start}" > "$dir/status.txt"; echo "   $tool: skipped (${skip_reason:-could not start})" >&2
            stop_server; continue
        fi
        turl="$(tool_url "$row" "$tool" "$url")"
        if ! tool_ready "$row" "$kind" "$turl" "$tool"; then
            echo "failed: did not start (see log.txt)" > "$dir/status.txt"
            docker logs "$PREFIX-server" > "$dir/log.txt" 2>&1 || true
            stop_server; continue
        fi
        if [ "$tool:$kind" = litellm:tokens ]; then litellm_keys; fi
        why="$(tool_check "$row" "$kind" "$turl")"; mv "$work/headers.tmp" "$dir/headers.txt" 2>/dev/null || true
        if [ -n "$why" ]; then
            echo "invalid: $why" > "$dir/status.txt"; echo "   $tool: invalid ($why)" >&2
            cp "$work/body.tmp" "$dir/body.txt" 2>/dev/null || true
            docker logs "$PREFIX-server" > "$dir/log.txt" 2>&1 || true
            stop_server; continue
        fi
        load "$row" "$warmup" /dev/null "$turl"
        for i in $(seq 1 "$runs"); do load "$row" "$duration" "$dir/run$i.txt" "$turl"; done
        echo "ok" > "$dir/status.txt"
        docker logs "$PREFIX-server" > "$dir/log.txt" 2>&1 || true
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
