#!/usr/bin/env bash
# HTTP/3 to backends (`h3://`): Allium proxies plain HTTP/1.1 and HTTP/2
# clients to two HTTP/3 servers, another Allium and aioquic (BSD-3-Clause,
# a test tool only, tests/h3/server.py), and checks small and large
# replies, request bodies larger than the backend's flow-control window,
# trailers, connection reuse, Retry from either server, a backend that
# restarts under a pooled connection, a certificate that doesn't verify,
# a backend that never answers, and health checks over HTTP/3.
# Needs python3 with venv, curl with HTTP/2, openssl, and network access
# to PyPI. Run from the repository root: tests/h3/upstream.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$work"; }
trap cleanup EXIT
unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy ALL_PROXY all_proxy
python3 -m venv "$work/venv" > /dev/null
"$work/venv/bin/pip" install -q --disable-pip-version-check aioquic==1.9.3 > /dev/null
ail=$(tools/ail.sh --path)
"$ail" build . -o "$work/allium" > /dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$work/key.pem" \
    -out "$work/cert.pem" -days 2 -subj /CN=localhost -addext subjectAltName=DNS:localhost 2>/dev/null
mkdir -p "$work/www"
head -c 2000000 /dev/zero | tr '\0' 'b' > "$work/www/big.txt"
head -c 300000 /dev/urandom > "$work/small.bin"
head -c 3000000 /dev/urandom > "$work/large.bin"
base=$(( 20000 + RANDOM % 20000 ))
h3a=$base          # Allium, HTTP/3
h3r=$((base + 1))  # Allium, HTTP/3 with Retry
aq=$((base + 2))   # aioquic
aqr=$((base + 3))  # aioquic with Retry
dead=$((base + 4)) # nothing listens
front=$((base + 5))
tlsfront=$((base + 6))
w=$work
cat > "$w/backend.conf" <<EOF
localhost:$h3a
    tls $w/cert.pem $w/key.pem
    http3 on
    /hello
        respond 200 "hello over h3"
    root $w/www
    files

localhost:$h3r
    tls $w/cert.pem $w/key.pem
    http3 on
    http3_retry on
    respond 200 "after a retry"
EOF
cat > "$w/front.conf" <<EOF
upstream healthy
    server h3://localhost:$aq
    server h3://localhost:$dead
    tls_ca $w/cert.pem
    health /echo every 500ms timeout 300ms
    retries 0
    connect_timeout 300ms

127.0.0.1:$front
    max_body 8mb
    /allium/*
        proxy -> h3://localhost:$h3a
            tls_ca $w/cert.pem
            pass_host off
            strip_prefix /allium
    /allium-retry
        proxy -> h3://localhost:$h3r
            tls_ca $w/cert.pem
            pass_host off
    /aq-retry/*
        proxy -> h3://localhost:$aqr
            tls_ca $w/cert.pem
            strip_prefix /aq-retry
    /untrusted/*
        proxy -> h3://localhost:$aq
            connect_timeout 2s
    /dead/*
        proxy -> h3://localhost:$dead
            tls_ca $w/cert.pem
            connect_timeout 1s
    /health/*
        proxy -> healthy
            strip_prefix /health
    proxy -> h3://localhost:$aq
        tls_ca $w/cert.pem

localhost:$tlsfront
    tls $w/cert.pem $w/key.pem
    proxy -> h3://localhost:$aq
        tls_ca $w/cert.pem
EOF
aioquic() { "$w/venv/bin/python" -I tests/h3/server.py "$@" > /dev/null 2>&1 & pids+=($!); aq_pid=$!; }
aioquic "$aq" "$w/cert.pem" "$w/key.pem"
aioquic "$aqr" "$w/cert.pem" "$w/key.pem" --retry
"$w/allium" run "$w/backend.conf" 2> "$w/backend.err" & pids+=($!)
"$w/allium" run "$w/front.conf" 2> "$w/front.err" & pids+=($!)
sleep 1.5
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fail=1; fi; }
get() { curl -s --max-time 20 "$@" || true; }
f="http://127.0.0.1:$front"
code() { get -o /dev/null -w '%{http_code}' "$@"; }
check "Allium backend" "$(get "$f/allium/hello")" "hello over h3"
check "Allium backend, 2 MB file" "$(get "$f/allium/big.txt" | wc -c | tr -d ' ')" "2000000"
check "Allium backend, 300 KB body" "$(get -X POST --data-binary @"$w/small.bin" "$f/allium/hello")" "hello over h3"
check "Allium backend with Retry" "$(get "$f/allium-retry")" "after a retry"
check "aioquic backend" "$(get "$f/echo")" "GET /echo 0 authority=127.0.0.1:$front"
check "reply headers" "$(get -D - -o /dev/null "$f/echo" | tr -d '\r' | grep -c '^x-backend: aioquic$')" "1"
check "status" "$(code "$f/status/418")" "418"
check "404" "$(code "$f/nothing")" "404"
# Larger than aioquic's 1 MB stream window, both ways.
check "3 MB body" "$(get -X POST --data-binary @"$w/large.bin" "$f/echo")" "POST /echo 3000000 authority=127.0.0.1:$front"
check "3 MB reply" "$(get "$f/big?n=3000000" | wc -c | tr -d ' ')" "3000000"
# Trailers reach an HTTP/2 client (gRPC needs them).
check "trailers" "$(get --http2 --cacert "$w/cert.pem" -D - -o /dev/null "https://localhost:$tlsfront/trailers" | tr -d '\r' | grep -E '^(grpc-status|x-sum):' | tr '\n' ' ')" "grpc-status: 0 x-sum: 42 "
# One connection carries request after request.
conns() { for _ in 1 2 3 4; do get -D - -o /dev/null "$f/echo" | tr -d '\r' | awk '/^x-conn:/ { print $2 }'; done | sort -u | wc -l | tr -d ' '; }
check "connection reused" "$(conns)" "1"
check "aioquic with Retry" "$(get "$f/aq-retry/echo")" "GET /echo 0 authority=127.0.0.1:$front"
# The backend restarts: the pooled connection hears nothing back, and the
# request goes on a new one within a few seconds.
kill "$aq_pid"; sleep 0.3
aioquic "$aq" "$w/cert.pem" "$w/key.pem"; sleep 1
start=$(date +%s)
check "after a backend restart" "$(get "$f/echo")" "GET /echo 0 authority=127.0.0.1:$front"
check "restart noticed quickly" "$(( $(date +%s) - start < 4 ))" "1"
check "untrusted certificate" "$(code "$f/untrusted/echo")" "502"
check "logged why" "$(grep -c "doesn't lead to a trusted root" "$w/front.err" || true)" "1"
check "backend that never answers" "$(code "$f/dead/echo")" "502"
# Health checks over HTTP/3 take the dead backend out, so with no retries
# every request still reaches the live one.
sleep 2
check "health checks" "$(for _ in 1 2 3 4 5 6; do code "$f/health/echo"; echo; done | sort | uniq -c | awk '{ print $1, $2 }' | tr '\n' ' ')" "6 200 "
if [ "$fail" = 1 ]; then echo "--- front stderr"; cat "$w/front.err"; echo "--- backend stderr"; cat "$w/backend.err"; exit 1; fi
echo "h3 upstreams: all passed"
