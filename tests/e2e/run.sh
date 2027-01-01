#!/usr/bin/env bash
# End-to-end tests: builds Allium and a small AIL backend, starts them on
# local ports, and checks real requests with curl (HTTP/1.1, HTTP/2, TLS
# with SNI, static files, compression, the proxy, balancing, retries,
# health checks and WebSockets). Run from the repository root:
#
#   tests/e2e/run.sh
#
# Needs curl (with HTTP/2) and openssl. Prints one line per failure and a
# summary; exits 1 when anything failed.
set -uo pipefail
# Git Bash or MSYS on Windows: no SO_REUSEPORT, Windows programs end lines
# with CRLF, and allium.exe reads paths written into its configuration
# as Windows paths, so `root` and `work` are E:/... there (`pwd -W`).
windows=""
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) windows=1 ;; esac
pwd_() { if [ -n "$windows" ]; then pwd -W; else pwd; fi; }
# Paths are E:/... already, so Git Bash must not rewrite arguments such as
# `-subj /CN=localhost` or `/ws` into Windows paths.
[ -n "$windows" ] && export MSYS_NO_PATHCONV=1
# With no path conversion a Windows program needs NUL, not /dev/null.
null=/dev/null; [ -n "$windows" ] && null=NUL
[ -n "$windows" ] && [ -n "${AIL_SRC:-}" ] && export AIL_SRC="$(cygpath -m "$AIL_SRC")"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd_)"
cd "$root"
ail="$(tools/ail.sh --path)"
work="$(cd "$(mktemp -d)" && pwd_)"
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$work"; }
trap cleanup EXIT
export NO_PROXY='*' no_proxy='*'
curl_() { curl --noproxy '*' -s --max-time 10 "$@"; }
# Admin changes put a whole configuration in force, which takes longer on a
# loaded machine; a failure shows curl's own error.
admin_() { curl --noproxy '*' -sS --max-time 30 "$@"; }
# A python3 whose ssl module speaks TLS 1.3 (macOS's own is built on
# LibreSSL 2.8, which doesn't); empty when there is none.
tls_python=""
for p in python3.13 python3.12 python3.11 python3.10 python3; do
    if command -v "$p" >/dev/null && "$p" -c 'import ssl, sys; sys.exit(0 if ssl.HAS_TLSv1_3 else 1)' 2>/dev/null; then
        tls_python="$p"
        break
    fi
done

mkdir -p .build
"$ail" build . -o .build/allium || { echo "e2e: allium does not build"; exit 1; }
"$ail" build tests/e2e/backend.ail -o "$work/backend" || { echo "e2e: the backend does not build"; exit 1; }
"$ail" build tests/e2e/wsclient.ail -o "$work/wsclient" || { echo "e2e: the WebSocket client does not build"; exit 1; }
"$ail" build tests/e2e/h2ws.ail -o "$work/h2ws" || { echo "e2e: the HTTP/2 WebSocket client does not build"; exit 1; }
"$ail" build tests/e2e/fcgi.ail -o "$work/fcgi" || { echo "e2e: the FastCGI responder does not build"; exit 1; }
"$ail" build tests/e2e/grpc.ail -o "$work/grpc" || { echo "e2e: the gRPC server does not build"; exit 1; }

# Below the kernel's ephemeral ports (32768 and up on Linux), so an outgoing
# connection never holds a port the test is about to listen on.
base=$((20000 + RANDOM % 12000))
http=$base; https=$((base + 1)); b1=$((base + 2)); b2=$((base + 3)); php=$((base + 4)); fc=$((base + 5)); mtls=$((base + 6)); st1=$((base + 7)); st2=$((base + 8)); st3=$((base + 9)); st4=$((base + 10)); mport=$((base + 11)); lca=$((base + 12)); aport=$((base + 13)); st5=$((base + 16)); dead=$((base + 17)); st6=$((base + 18)); scg=$((base + 19)); uwg=$((base + 20)); rds=$((base + 21)); gr=$((base + 22)); ocp=$((base + 23)); ppp=$((base + 41)); rdst=$((base + 43)); ppt=$((base + 44)); st7=$((base + 45))
mkdir -p "$work/www/sub" "$work/logs" "$work/provided" "$work/named" "$work/protected"
printf 'here' > "$work/named/here.txt"
printf 'kept' > "$work/protected/here.txt"
printf 'http://provided.test:%s\n    respond 200 "from provider"\n' "$http" > "$work/provided/p.conf"
mkdir -p "$work/v1/kv/allium"
printf 'http://consul.test:%s\n    respond 200 "from consul"\n' "$http" > "$work/v1/kv/allium/consul"
printf 'http://etcd.test:%s\n    respond 200 "from etcd"\n' "$http" > "$work/etcd.conf"
mkdir -p "$work/docker/containers"
printf '[{"Names":["/one"],"State":"running","Labels":{"allium.host":"http://docker.test:%s","allium.port":"%s"},"NetworkSettings":{"Networks":{"lo":{"IPAddress":"127.0.0.1"}}}}]' "$http" "$b1" > "$work/docker/containers/json"
echo '<h1>home</h1>' > "$work/www/index.html"
echo sub > "$work/www/sub/index.html"
echo secret > "$work/www/.env"
echo 'custom not found' > "$work/www/404.html"
echo 's3cret' > "$work/oidc.secret"
echo '<style>p { margin: 0 }</style><p>{status} {status_text} at {path}</p>' > "$work/www/tpl.html"
echo "alice:$(echo 'open sesame' | .build/allium hash-password --rounds 1000)" > "$work/users"
printf 'ci:key-one\nops:sha256:%s\n' "$(printf 'key-two' | openssl dgst -sha256 | sed 's/.*= //')" > "$work/keys"
printf 'jwt-secret' > "$work/jwt.key"
mkdir -p "$work/php/blog"
for f in index info redirect missing big blog/index; do echo '<?php' > "$work/php/$f.php"; done
echo 'body { }' > "$work/php/style.css"
echo secret > "$work/php/.env"
head -c 200000 /dev/zero | tr '\0' 'a' > "$work/www/big.txt"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$work/key.pem" -out "$work/cert.pem" -days 2 -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost,DNS:other.test 2>/dev/null

# A client CA and one client certificate it signed, for client_ca.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$work/ca.key" -out "$work/ca.pem" -days 2 -subj /CN=test-ca 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$work/client.key" -out "$work/client.csr" -subj /CN=tester 2>/dev/null
printf 'extendedKeyUsage=clientAuth\n' > "$work/client.ext"
openssl x509 -req -in "$work/client.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -CAcreateserial \
    -out "$work/client.pem" -days 2 -extfile "$work/client.ext" 2>/dev/null

# A certificate from that CA whose OCSP responder is openssl's, for stapling.
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$work/ocsp.key" -out "$work/ocsp.csr" -subj /CN=ocsp.test 2>/dev/null
printf 'subjectAltName=DNS:ocsp.test\nauthorityInfoAccess=OCSP;URI:http://127.0.0.1:%s\n' "$ocp" > "$work/ocsp.ext"
openssl x509 -req -in "$work/ocsp.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -set_serial 7 \
    -out "$work/ocsp.pem" -days 2 -extfile "$work/ocsp.ext" 2>/dev/null
cat "$work/ocsp.pem" "$work/ca.pem" > "$work/ocsp-chain.pem"
printf 'V\t991231235959Z\t\t07\tunknown\t/CN=ocsp.test\n' > "$work/ocsp-index.txt"

cat > "$work/allium.conf" <<CONF
global
    bind 127.0.0.1
    metrics 127.0.0.1:$mport
    storage $work/data
    admin 127.0.0.1:$aport
    trusted_proxies 127.0.0.1
    geoip $root/testdata/tiny.mmdb
    provider http http://127.0.0.1:$http/provided/p.conf every 1s
    provider consul http://127.0.0.1:$http key allium/consul every 1s
    provider etcd http://127.0.0.1:$b1 key $work/etcd.conf every 1s
    provider redis redis://:pw@127.0.0.1:$rds/1 key allium/redis every 1s
    provider redis rediss://:pw@127.0.0.1:$rdst/1 key allium/rediss every 1s
        tls_ca $work/cert.pem
        tls_server_name localhost
    provider docker http://127.0.0.1:$http/docker every 1s
    watch on
    tracing http://127.0.0.1:$b2 sample 1
    log $work/logs/access.log format json
    grace 1s

chain hardened
    header X-Frame-Options DENY
    use tiny_limit

chain tiny_limit
    limit 1/min per ip burst 1 nodelay

:$http
    root $work/www
    files
    http2 on
    rewrite /legacy/* -> /sub/{1}
    crawlers allow
        block GPTBot
        pay CCBot
        price "USD 0.01"
        robots on
    compress gzip, br, zstd
    header X-Test yes
    /api/*
        proxy -> 127.0.0.1:$b1, 127.0.0.1:$b2
            health /healthz every 1s
    /sticky/*
        proxy -> 127.0.0.1:$b1, 127.0.0.1:$b2
            sticky cookie srv
            strip_prefix /sticky
    /mirror/*
        proxy -> 127.0.0.1:$b1
            strip_prefix /mirror
            mirror -> 127.0.0.1:$b2
    /llm/*
        tokens 100/min per key
        proxy -> 127.0.0.1:$b1
            generation_timeout 5m
    /sse/*
        tokens 30/min per key
        proxy -> 127.0.0.1:$b1
    /queue/*
        proxy -> 127.0.0.1:$b1, 127.0.0.1:$b2
            balance queue-depth
            load_header X-Load
    /mcp
        mcp -> 127.0.0.1:$b1
            deny_tools delete
    /cached/*
        cache
            ttl 1m
            disk $work/cache
        proxy -> 127.0.0.1:$b1
    /one/*
        proxy -> 127.0.0.1:$b1
            strip_prefix /one
            header_up X-From allium
    /pp/*
        proxy -> 127.0.0.1:$b1
            proxy_protocol on
            strip_prefix /pp
    /pp2/*
        proxy -> 127.0.0.1:$st2
            proxy_protocol v2
            strip_prefix /pp2
    /old
        redirect -> /new 302
    /provided/*
        root $work
    /v1/kv/*
        root $work
    /docker/*
        root $work
        files
    /rolled
        log $work/logs/rolled.log format common roll 300b keep 2
        respond 200 "r"
    /readonly
        methods GET
        respond 200 "read"
    /down
        maintenance on retry 2m
        respond 200 "up"
    /swapped
        replace stout strong
        respond 200 "short and stout"
    /swap/*
        replace one uno
        proxy -> 127.0.0.1:$b1
            strip_prefix /swap
    /geo
        deny_countries zz
        respond 200 "from {country}"
    /whoami
        respond 200 "{remote_ip}"
    /named/*
        root $work
        try {path}, @named
        files
    @named
        respond 200 "named {uri}"
    /accel/*
        proxy -> 127.0.0.1:$b1
            accel_redirect on
    /noaccel/*
        proxy -> 127.0.0.1:$b1
    /protected/*
        internal on
        root $work
        files
    @pulled
        respond 200 "pulled {uri}"
    /uplog/*
        log $work/logs/up.log template "{upstream_status} {upstream_header.Location} {response_header.Location} {upstream_duration_s} {duration_s}"
        proxy -> 127.0.0.1:$b1
            strip_prefix /uplog
    /teapot
        respond 418 "short and stout"
    /chained
        use hardened
        respond 200 "chained"
    /limited
        limit 2/min per ip burst 1 nodelay
        respond 200 "ok"
    /cors/*
        cors https://app.test
            methods GET, POST
            max_age 10m
        respond 200 "data"
    /pages/*
        errors 404 -> /404.html
    /sso/*
        auth oidc http://127.0.0.1:$b1 client allium secret $work/oidc.secret callback /sso/.callback
        respond 200 "hi {remote_user}"
    /tpl/*
        errors 404 -> /tpl.html template
    /echo.Echo/*
        proxy -> grpc://127.0.0.1:$gr
    /unix.Echo/*
        proxy -> grpc://unix:$work/grpc.sock
    /h2up/*
        proxy -> h2c://127.0.0.1:$gr
    /rfc7239/*
        proxy -> 127.0.0.1:$b1
            forwarded on
            strip_prefix /rfc7239
    /upload/*
        max_body 3mb
        proxy -> 127.0.0.1:$b1
            stream_requests on
    /peruser
        auth basic $work/users realm Test
        limit 1/min per user nodelay
        respond 200 "hi {remote_user}"
    /basic
        auth basic $work/users realm Test
        respond 200 "hi {remote_user}"
    /keys
        auth keys $work/keys
        respond 200 "hi {remote_user}"
    /jwt
        auth jwt $work/jwt.key issuer allium-test
        respond 200 "hi {remote_user}"
    /fwd
        auth forward http://127.0.0.1:$b1/auth
        respond 200 "hi {remote_user}"
    /private/*
        deny all
    /ws
        proxy -> 127.0.0.1:$b1
    /nows
        proxy -> 127.0.0.1:$b1
            websocket off

stream :$st1
    proxy -> 127.0.0.1:$b1

:$ppp
    proxy_protocol on
    http2 on
    respond 200 "{remote_ip}"

stream :$st2
    proxy_protocol on
    proxy -> 127.0.0.1:$b1
        proxy_protocol on

stream :$st3
    tls $work/cert.pem $work/key.pem
    proxy -> 127.0.0.1:$b1

localhost:$ppt
    tls
        cert $work/cert.pem
        key $work/key.pem
    proxy_protocol on
    respond 200 "{remote_ip}"

stream :$st7
    tls $work/cert.pem $work/key.pem
    proxy_protocol on
    proxy -> 127.0.0.1:$b1

stream :$st5
    proxy -> 127.0.0.1:$b1, 127.0.0.1:$dead
        health tcp every 1s

stream :$st6
    sni localhost, *.example.test -> 127.0.0.1:$https

stream :$st4
    deny 127.0.0.0/8
    proxy -> 127.0.0.1:$b1

https://app.localhost:$lca, https://127.0.0.1:$lca
    respond 200 "local"

intra.example.com:$lca
    tls internal
    respond 200 "intra"

localhost:$mtls
    tls
        cert $work/cert.pem
        key $work/key.pem
        client_ca $work/ca.pem
    respond 200 "hi {tls_client_name}"

:$php
    root $work/php
    try {path} {path}/ /index.php
    fastcgi -> 127.0.0.1:$fc
        split .php
        param APP_ENV test
    /s/*
        scgi -> 127.0.0.1:$scg
            param APP_ENV scgi
    /u/*
        uwsgi -> 127.0.0.1:$uwg
    /broken/*
        proxy -> 127.0.0.1:$dead
            breaker 50 min 2 open 30s

ocsp.test:$https
    tls $work/ocsp-chain.pem $work/ocsp.key
    respond 200 "stapled"

localhost:$https, other.test:$https
    tls $work/cert.pem $work/key.pem
    root $work/www
    files
    hsts 30d
    /api/*
        proxy -> 127.0.0.1:$b1
    /ws
        proxy -> 127.0.0.1:$b1
    /echo.Echo/*
        proxy -> grpc://127.0.0.1:$gr
CONF

"$work/backend" one "127.0.0.1:$b1" & pids+=($!)
"$work/backend" two "127.0.0.1:$b2" "$work/traces.jsonl" & pids+=($!)
"$work/fcgi" "127.0.0.1:$fc" "127.0.0.1:$scg" "127.0.0.1:$uwg" & pids+=($!)
"$work/grpc" serve "127.0.0.1:$gr" & pids+=($!)
"$work/grpc" serve "unix:$work/grpc.sock" & pids+=($!)
openssl ocsp -index "$work/ocsp-index.txt" -port "$ocp" -rsigner "$work/ca.pem" -rkey "$work/ca.key" \
    -CA "$work/ca.pem" -nmin 60 > /dev/null 2>&1 & pids+=($!)
# Redis, for the redis provider, when it is installed.
if command -v redis-server > /dev/null; then
    # The same server answers TLS (rediss://) on a second port.
    redis-server --port "$rds" --bind 127.0.0.1 --save '' --appendonly no --requirepass pw \
        --tls-port "$rdst" --tls-cert-file "$work/cert.pem" --tls-key-file "$work/key.pem" \
        --tls-ca-cert-file "$work/cert.pem" --tls-auth-clients no > /dev/null & pids+=($!)
    for _ in $(seq 50); do redis-cli -p "$rds" -a pw --no-auth-warning ping > /dev/null 2>&1 && break; sleep 0.1; done
    printf 'http://redis.test:%s\n    respond 200 "from redis"\n' "$http" | redis-cli -p "$rds" -a pw --no-auth-warning -n 1 -x set allium/redis > /dev/null
    printf 'http://rediss.test:%s\n    respond 200 "from redis over TLS"\n' "$http" | redis-cli -p "$rds" -a pw --no-auth-warning -n 1 -x set allium/rediss > /dev/null
fi
.build/allium run "$work/allium.conf" 2> "$work/allium.err" & apid=$!; pids+=($apid)
for _ in $(seq 50); do curl_ -o "$null" "http://127.0.0.1:$http/" && break; sleep 0.1; done

pass=0; fail=0
expect() { # NAME ACTUAL EXPECTED
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1: got [$2], want [$3]"; fi
}
code() { curl_ -o "$null" -w '%{http_code}' "$@"; }
H="http://127.0.0.1:$http"
# What this curl can do: HTTP/2, and PEM files for --cacert and --cert
# (Windows' own curl uses Schannel, which has neither). A check that needs
# what it lacks is skipped and counted.
skipped=0
has_h2=""; curl -V | grep -q 'HTTP2' && has_h2=1
has_pem=""; curl -V | head -n 1 | grep -q 'Schannel' || has_pem=1
need() { # h2|pem, then the check
    local what="$1"; shift
    case "$what" in
        h2) [ -n "$has_h2" ] && { "$@"; return; } ;;
        pem) [ -n "$has_pem" ] && { "$@"; return; } ;;
    esac
    skipped=$((skipped + 1))
}
# "CODE LOCATION" of a redirect, LOCATION made absolute, from the header
# itself (a curl's own %{redirect_url} can come out empty).
redirect_of() {
    local out loc
    out="$(curl_ -o "$null" -D - -w 'CODE %{http_code}' "$@" | tr -d '\r')"
    loc="$(printf '%s\n' "$out" | grep -i '^location:' | head -n 1 | cut -d' ' -f2-)"
    case "$loc" in /*) loc="$(printf '%s' "${@: -1}" | grep -o '^[a-z]*://[^/]*')$loc" ;; esac
    echo "${out##*CODE } $loc"
}

# Static files.
expect "index" "$(curl_ "$H/")" "<h1>home</h1>"
expect "directory redirect" "$(redirect_of "$H/sub")" "301 $H/sub/"
expect "hidden file" "$(code "$H/.env")" "404"
expect "traversal" "$(code --path-as-is "$H/../../etc/passwd")" "400"
expect "range" "$(curl_ -r 0-4 "$H/big.txt")" "aaaaa"
etag="$(curl_ -I "$H/index.html" | tr -d '\r' | awk -F': ' 'tolower($1)=="etag"{print $2}')"
expect "if-none-match" "$(code -H "If-None-Match: $etag" "$H/index.html")" "304"
expect "header" "$(curl_ -I "$H/" | tr -d '\r' | grep -i '^x-test:' | cut -d' ' -f2)" "yes"
expect "deny" "$(code "$H/private/x")" "403"
expect "respond" "$(curl_ -w ' %{http_code}' "$H/teapot")" "short and stout 418"
expect "redirect" "$(redirect_of "$H/old")" "302 $H/new"
expect "named route file" "$(curl_ "$H/named/here.txt")" "here"
expect "named route" "$(curl_ "$H/named/gone?x=1")" "named /named/gone?x=1"
expect "named route by path" "$(code "$H/@named")" "404"
expect "x-accel-redirect" "$(curl_ -D "$work/accel.h" "$H/accel/file") $(tr -d '\r' < "$work/accel.h" | grep -iE '^content-(type|disposition):' | sort | cut -d' ' -f2 | tr '\n' ' ')" "kept attachment text/x-accel "
expect "x-accel-redirect to a named route" "$(curl_ "$H/accel/named")" "pulled /accel/named"
expect "x-accel-redirect off" "$(curl_ -w '%{http_code}' "$H/noaccel/file")" "200"
expect "internal route" "$(code "$H/protected/here.txt")" "404"

# Middleware: rate limits, CORS and error pages.
codes="$(for i in 1 2 3; do code "$H/limited"; echo; done | tr '\n' ' ')"
expect "limit" "$codes" "200 200 429 "
expect "limit retry-after" "$(curl_ -I "$H/limited" | tr -d '\r' | grep -i '^retry-after:' | cut -d' ' -f2)" "30"
pre="$(curl_ -X OPTIONS -o "$null" -w '%{http_code}' -D "$work/cors.h" -H 'Origin: https://app.test' -H 'Access-Control-Request-Method: POST' "$H/cors/x")"
expect "cors preflight" "$pre $(tr -d '\r' < "$work/cors.h" | grep -i '^access-control-allow-methods:' | cut -d' ' -f2-)" "204 GET, POST"
expect "cors origin" "$(curl_ -I -H 'Origin: https://app.test' "$H/cors/x" | tr -d '\r' | grep -i '^access-control-allow-origin:' | cut -d' ' -f2)" "https://app.test"
expect "cors other origin" "$(curl_ -I -H 'Origin: https://evil.test' "$H/cors/x" | tr -d '\r' | grep -ci '^access-control-allow-origin:')" "0"
expect "error page" "$(curl_ -w ' %{http_code}' "$H/pages/missing")" "custom not found
 404"

# LLM traffic: token limits from reported usage, event streams, queue depth.
llm() { code -H "X-API-Key: $1" "$H/llm/v1/chat"; }
expect "tokens" "$(llm a) $(llm a) $(llm a) $(llm b)" "200 200 429 200"
expect "sse passes" "$(curl_ -H 'X-API-Key: s' "$H/sse/v1" | grep -c '^data:')" "3"
expect "sse tokens" "$(code -H 'X-API-Key: s' "$H/sse/v1") $(code -H 'X-API-Key: s' "$H/sse/v1")" "200 429"
# Equal backends share by chance until each has reported; after "one"
# (which reports a load of 9) has answered once, only "two" (load 0) is used.
qname() { curl_ "$H/queue/n" | sed 's/.*"name":"\([^"]*\)".*/\1/'; }
for i in $(seq 1 20); do [ "$(qname)" = one ] && break; done
names="$(for i in 1 2 3; do qname; echo; done | tr '\n' ' ')"
expect "queue depth" "$names" "two two two "

# The MCP gateway: a denied tool is refused here and hidden from lists.
rpc() { curl_ -H 'Content-Type: application/json' -d "$1" "$H/mcp"; }
expect "mcp allowed call" "$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search"}}')" '{"jsonrpc":"2.0","id":1,"result":{"called":"search"}}'
expect "mcp denied call" "$(rpc '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"delete"}}' | grep -c 'not allowed')" "1"
listed="$(rpc '{"jsonrpc":"2.0","id":3,"method":"tools/list"}')"
expect "mcp list filtered" "$(echo "$listed" | grep -c '"search"') $(echo "$listed" | grep -c '"delete"')" "1 0"

# The response cache.
first="$(curl_ -D "$work/c1.h" "$H/cached/a")"
second="$(curl_ -D "$work/c2.h" "$H/cached/a")"
status() { tr -d '\r' < "$1" | grep -i '^cache-status:' | cut -d' ' -f2-; }
expect "cache miss" "$(status "$work/c1.h")" "allium; fwd=miss; stored"
expect "cache hit" "$(status "$work/c2.h")" "allium; hit"
expect "cache same body" "$([ "$first" = "$second" ] && [ -n "$first" ] && echo same)" "same"
expect "cache on disk" "$(find "$work/cache" -type f | wc -l | tr -d ' ')" "1"
expect "cache key by uri" "$(curl_ -D - -o "$null" "$H/cached/b" | tr -d '\r' | grep -i '^cache-status:' | cut -d' ' -f2-)" "allium; fwd=miss; stored"

# AI crawlers.
expect "crawler block" "$(code -A 'Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)' "$H/")" "403"
expect "crawler pay" "$(code -A 'CCBot/2.0 (https://commoncrawl.org/faq/)' "$H/")" "402"
expect "crawler allowed" "$(code -A 'Mozilla/5.0 (compatible; ClaudeBot/1.0)' "$H/")" "200"
expect "robots.txt" "$(curl_ "$H/robots.txt" | grep -A1 '^User-agent: GPTBot' | tail -1)" "Disallow: /"

# Chains, one using another.
expect "chain header" "$(curl_ -I "$H/chained" | tr -d '\r' | grep -i '^x-frame-options:' | cut -d' ' -f2)" "DENY"
expect "chain limit" "$(code "$H/chained") $(code "$H/chained")" "200 429"

# Rewrites.
expect "rewrite" "$(curl_ "$H/legacy/")" "sub"

# Authentication.
expect "basic none" "$(code "$H/basic")" "401"
expect "basic challenge" "$(curl_ -I "$H/basic" | tr -d '\r' | grep -i '^www-authenticate:' | cut -d' ' -f2-)" 'Basic realm="Test", charset="UTF-8"'
expect "basic wrong" "$(code -u 'alice:nope' "$H/basic")" "401"
expect "limit per user" "$(code -u 'alice:open sesame' "$H/peruser") $(code -u 'alice:open sesame' "$H/peruser")" "200 429"
expect "basic right" "$(curl_ -u 'alice:open sesame' "$H/basic")" "hi alice"
expect "keys header" "$(curl_ -H 'X-API-Key: key-one' "$H/keys")" "hi ci"
expect "keys hashed bearer" "$(curl_ -H 'Authorization: Bearer key-two' "$H/keys")" "hi ops"
expect "keys wrong" "$(code -H 'X-API-Key: key-three' "$H/keys")" "401"
if command -v python3 >/dev/null; then
    tok="$(python3 - "$work/jwt.key" <<'PY'
import base64, hashlib, hmac, json, sys, time
e = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")
key = open(sys.argv[1], "rb").read()
def tok(claims):
    body = e(json.dumps({"alg": "HS256", "typ": "JWT"}).encode()) + b"." + e(json.dumps(claims).encode())
    return (body + b"." + e(hmac.new(key, body, hashlib.sha256).digest())).decode()
now = int(time.time())
print(tok({"sub": "bob", "iss": "allium-test", "exp": now + 600}), tok({"sub": "bob", "iss": "other", "exp": now + 600}))
PY
)"
    expect "jwt right" "$(curl_ -H "Authorization: Bearer ${tok% *}" "$H/jwt")" "hi bob"
    expect "jwt issuer" "$(code -H "Authorization: Bearer ${tok#* }" "$H/jwt")" "401"
fi
expect "forward in" "$(curl_ -H 'Authorization: Bearer letmein' "$H/fwd")" "hi alice"
expect "forward out" "$(curl_ -o "$null" -w '%{http_code} %{redirect_url}' "$H/fwd")" "302 $H/login"

# Compression, each algorithm round-tripped by curl.
for enc in gzip br zstd; do
    got="$(curl_ --compressed -H "Accept-Encoding: $enc" -D - -o "$work/got.$enc" "$H/big.txt" | tr -d '\r' | grep -i '^content-encoding:' | cut -d' ' -f2)"
    expect "compress $enc" "$got" "$enc"
    # A curl built without this decoder (macOS's has no br or zstd) can't check the body.
    feature=$enc; [ "$enc" = br ] && feature=brotli
    if [ "$enc" = gzip ] || curl -V | grep -qi "^features:.*\b$feature\b"; then
        expect "compress $enc body" "$(cmp -s "$work/got.$enc" "$work/www/big.txt" && echo same)" "same"
    fi
done

# A streamed proxy reply (over 64 KiB) is gzipped piece by piece.
got="$(curl_ -H 'Accept-Encoding: br, gzip' -D "$work/h.gz" "$H/one/big" | gunzip 2>/dev/null | wc -c | tr -d ' ')"
expect "streamed gzip" "$(tr -d '\r' < "$work/h.gz" | grep -i '^content-encoding:' | cut -d' ' -f2) $got" "gzip 200000"

# Strict parsing over the wire.
smuggle="$(printf 'POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n' | curl_ telnet://127.0.0.1:$http 2>/dev/null | head -1 | tr -d '\r')"
expect "CL with TE" "$smuggle" "HTTP/1.1 400 Bad Request"

# The proxy.
expect "proxy path" "$(curl_ "$H/api/x?q=1" | sed 's/.*"path":"\([^"]*\)".*/\1/')" "/api/x?q=1"
expect "proxy xff" "$(curl_ "$H/api/x" | sed 's/.*"xff":"\([^"]*\)".*/\1/')" "127.0.0.1"
for _ in $(seq 12); do curl_ -o "$null" "$H/rolled"; done
for _ in $(seq 30); do [ -f "$work/logs/rolled.log.2" ] && break; sleep 0.1; done
expect "log roll" "$(ls "$work/logs" | grep -c '^rolled\.log')" "3"
expect "log backend fields" "$(code "$H/uplog/auth")" "302"
for _ in $(seq 30); do [ -s "$work/logs/up.log" ] && break; sleep 0.1; done
expect "log backend fields line" "$(grep -cE '^302 /login /login [0-9]+\.[0-9]{3} [0-9]+\.[0-9]{3}$' "$work/logs/up.log")" "1"
# Providers are polled one after another from one task, and each changed answer is checked in full and
# applied like a reload, so on a slow host a site can take several seconds to appear or change: wait up to
# 30 s for each, and on a failure show what the providers logged.
provided() { # NAME EXPECTED SED CURL-ARGS...: waits until the reply, passed through `sed SED`, is EXPECTED
    local name="$1" want="$2" filter="$3" got="" i
    shift 3
    for i in $(seq 300); do got="$(curl_ "$@" | sed "$filter")"; [ "$got" = "$want" ] && break; sleep 0.1; done
    expect "$name" "$got" "$want"
    [ "$got" = "$want" ] || grep -i 'provider' "$work/allium.err" | tail -n 8 | sed 's/^/    allium: /'
}
provided "provider site" "from provider" "" -H 'Host: provided.test' "$H/"
printf 'http://provided.test:%s\n    respond 200 "changed"\n' "$http" > "$work/provided/p.conf"
provided "provider change" "changed" "" -H 'Host: provided.test' "$H/"
provided "consul provider" "from consul" "" -H 'Host: consul.test' "$H/"
provided "etcd provider" "from etcd" "" -H 'Host: etcd.test' "$H/"
provided "docker provider" "one" 's/.*"name":"\([^"]*\)".*/\1/' -H 'Host: docker.test' "$H/x"
if command -v redis-server > /dev/null; then
    provided "redis provider" "from redis" "" -H 'Host: redis.test' "$H/"
    provided "redis provider over TLS" "from redis over TLS" "" -H 'Host: rediss.test' "$H/"
fi
expect "methods allowed" "$(curl_ "$H/readonly")" "read"
expect "methods refused" "$(curl_ -X POST -D - -o "$null" "$H/readonly" | tr -d '\r' | grep -iE '^HTTP|^allow:' | tr '\n' ' ')" "HTTP/1.1 405 Method Not Allowed allow: GET, HEAD "
expect "maintenance" "$(curl_ -D - -o "$null" "$H/down" | tr -d '\r' | grep -iE '^HTTP|^retry-after:' | tr '\n' ' ')" "HTTP/1.1 503 Service Unavailable retry-after: 120 "
expect "replace" "$(curl_ "$H/swapped")" "short and strong"
expect "replace proxied" "$(curl_ "$H/swap/x" | grep -o '"name":"[a-z]*"')" '"name":"uno"'
expect "geoip allowed" "$(curl_ -H 'X-Forwarded-For: 198.51.100.4' "$H/geo")" "from YY"
expect "geoip denied" "$(code -H 'X-Forwarded-For: 203.0.113.9' "$H/geo")" "403"
expect "trusted proxy client" "$(curl_ -H 'X-Forwarded-For: 198.51.100.4, 203.0.113.9' "$H/whoami")" "203.0.113.9"
# stream_requests: bodies go to the backend as they arrive, whole and in
# order, with Content-Length or chunked as the client sent them.
head -c 2000000 /dev/urandom > "$work/up.bin"
expect "streamed upload" "$(curl_ -X POST --data-binary @"$work/up.bin" "$H/upload/x" | grep -o '"got":[0-9]*')" '"got":2000000'
expect "streamed chunked upload" "$(curl_ -X POST -H 'Transfer-Encoding: chunked' --data-binary @"$work/up.bin" "$H/upload/x" | grep -o '"got":[0-9]*')" '"got":2000000'
head -c 4000000 /dev/zero > "$work/big.bin"
expect "streamed upload over max_body" "$(code -X POST --data-binary @"$work/big.bin" "$H/upload/x")" "413"
expect "streamed chunked upload over max_body" "$(code -X POST -H 'Transfer-Encoding: chunked' --data-binary @"$work/big.bin" "$H/upload/x")" "413"
expect "keep-alive after a streamed upload" "$(curl_ -X POST --data-binary @"$work/up.bin" "$H/upload/a" -o "$null" --next -s "$H/upload/b" | grep -o '"path":"[^"]*"')" '"path":"/upload/b"'
expect "forwarded header" "$(curl_ "$H/rfc7239/x" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fwd"])')" "for=127.0.0.1;proto=http;host=\"127.0.0.1:$http\""
need h2 expect "oidc redirects to the provider" "$(curl_ -o "$null" -w '%{redirect_url}' "$H/sso/page" | cut -d'?' -f1)" "http://127.0.0.1:$b1/authorize"
expect "oidc login" "$(curl_ -L -c "$work/jar" -b "$work/jar" "$H/sso/page")" "hi alice@test"
expect "oidc session" "$(curl_ -b "$work/jar" "$H/sso/other")" "hi alice@test"
expect "oidc forged session" "$(code -H 'Cookie: allium_session=AAAA' "$H/sso/other")" "302"
expect "oidc callback without login" "$(code "$H/sso/.callback?code=x&state=y")" "400"
expect "grpc unary" "$("$work/grpc" call "127.0.0.1:$http" /echo.Echo/Say hi)" "echo: hi | status OK | x-note said"
expect "grpc server streaming" "$("$work/grpc" call "127.0.0.1:$http" /echo.Echo/Count x)" "1 | 2 | 3 | status OK"
expect "grpc over a unix socket" "$("$work/grpc" call "127.0.0.1:$http" /unix.Echo/Say hi)" "echo: hi | status OK | x-note said"
expect "grpc error status" "$("$work/grpc" call "127.0.0.1:$http" /echo.Echo/Fail x)" "status NOT_FOUND: no such thing"
# The three calls above went over one pooled HTTP/2 connection to the
# backend, which stays open for the next request (Linux only: it counts
# the backend's established sockets in /proc/net/tcp).
if [ -r /proc/net/tcp ]; then
    grp="$(printf ':%04X' "$gr")"
    expect "grpc backend connection reused" "$(awk -v p="$grp" '$2 ~ p"$" && $4 == "01"' /proc/net/tcp | wc -l | tr -d ' ')" "1"
    "$work/grpc" call "127.0.0.1:$http" /echo.Echo/Say again > /dev/null
    expect "grpc backend connection still one" "$(awk -v p="$grp" '$2 ~ p"$" && $4 == "01"' /proc/net/tcp | wc -l | tr -d ' ')" "1"
fi
if command -v python3 >/dev/null; then
    # gRPC-Web: a browser-style call over HTTP/1.1 becomes gRPC to the backend,
    # and the trailers come back as the body's last frame.
    gw() { # CONTENT-TYPE: prints the messages and trailers of a Say call
        python3 - "$http" "$1" <<'PY'
import base64, http.client, sys
port, ct = int(sys.argv[1]), sys.argv[2]
body = b"\x00\x00\x00\x00\x02hi"
if "text" in ct:
    body = base64.b64encode(body)
c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
c.request("POST", "/echo.Echo/Say", body, {"Content-Type": ct, "X-Grpc-Web": "1"})
r = c.getresponse()
data = r.read()
if "text" in r.getheader("content-type"):
    data = base64.b64decode(data)
out = [r.getheader("content-type")]
i = 0
while i + 5 <= len(data):
    flag, n = data[i], int.from_bytes(data[i + 1:i + 5], "big")
    part = data[i + 5:i + 5 + n]
    out.append(("T " + ",".join(sorted(l for l in part.decode().split("\r\n") if l))) if flag & 0x80 else part.decode())
    i += 5 + n
print(" | ".join(out))
PY
    }
    expect "grpc-web" "$(gw application/grpc-web+proto)" "application/grpc-web+proto | echo: hi | T grpc-status: 0,x-note: said"
    expect "grpc-web text" "$(gw application/grpc-web-text)" "application/grpc-web-text | echo: hi | T grpc-status: 0,x-note: said"
fi
expect "h2c backend" "$(code "$H/h2up/x")" "415"
expect "templated error page" "$(curl_ "$H/tpl/a%3Cb%3E")" '<style>p { margin: 0 }</style><p>404 Not Found at /tpl/a&lt;b&gt;</p>'
expect "trusted proxy xff" "$(curl_ -H 'X-Forwarded-For: 203.0.113.9' "$H/api/x" | sed 's/.*"xff":"\([^"]*\)".*/\1/')" "203.0.113.9, 127.0.0.1"
expect "strip_prefix" "$(curl_ "$H/one/y" | sed 's/.*"path":"\([^"]*\)".*/\1/')" "/y"
expect "post body" "$(curl_ -d 'hello' "$H/api/p" | sed 's/.*"got":\([0-9]*\).*/\1/')" "5"
expect "chunked body" "$(curl_ "$H/one/chunked" | wc -l | tr -d ' ')" "3"
expect "large body" "$(curl_ "$H/one/big" | wc -c | tr -d ' ')" "200000"
names="$(for i in 1 2 3 4; do curl_ "$H/api/n" | sed 's/.*"name":"\([^"]*\)".*/\1/'; echo; done | sort | uniq -c | awk '{print $1}' | tr '\n' ' ')"
expect "round-robin" "$names" "2 2 "
curl_ -o "$null" "http://127.0.0.1:$b2/sick"
sleep 2.5
names="$(for i in 1 2 3 4; do curl_ "$H/api/n" | sed 's/.*"name":"\([^"]*\)".*/\1/'; echo; done | sort -u | tr '\n' ' ')"
expect "health check" "$names" "one "
curl_ -o "$null" "http://127.0.0.1:$b2/well"

# Cleartext HTTP/2 (h2c with prior knowledge) beside HTTP/1.1.
need h2 expect "h2c" "$(curl_ --http2-prior-knowledge -o "$null" -w '%{http_version} %{http_code}' "$H/")" "2 200"
need h2 expect "h2c proxy" "$(curl_ --http2-prior-knowledge "$H/one/y" | sed 's/.*"path":"\([^"]*\)".*/\1/')" "/y"
expect "h1 beside h2c" "$(curl_ --http1.1 -o "$null" -w '%{http_version} %{http_code}' "$H/")" "1.1 200"
# h2c by Upgrade: the request that asks is answered on stream 1, and the
# connection goes on as HTTP/2.
need h2 expect "h2c upgrade" "$(curl_ --http2 -o "$null" -o "$null" -w '%{http_version} %{num_connects} ' "$H/" "$H/index.html")" "2 1 2 0 "
need h2 expect "h2c upgrade post" "$(curl_ --http2 -d 'abc' "$H/one/y" | grep -o '"got":[0-9]*')" '"got":3'

# WebSocket proxying.
expect "websocket" "$("$work/wsclient" "ws://127.0.0.1:$http/ws" 3 2>&1 | tr '\n' ' ')" "one: m0 one: m1 one: m2 "
expect "websocket off" "$(code -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "$H/nows")" "200"
expect "websocket then http" "$(code "$H/")" "200"
# WebSocket over HTTP/2 (RFC 8441): extended CONNECT on an h2c connection,
# with a plain request answered beside it.
expect "websocket over h2" "$("$work/h2ws" "$http" /ws 3 2>&1 | sort | tr '\n' ' ')" "extended connect 1 one: m0 one: m1 one: m2 stream 1 status 200 stream 3 status 200 "
expect "websocket over h2, no proxy" "$("$work/h2ws" "$http" /nows 1 2>&1 | grep status | head -1)" "stream 1 status 501"

# TLS, SNI and HTTP/2.
S="https://localhost:$https"
need h2 expect "h2" "$(curl_ -k --http2 -o "$null" -w '%{http_version} %{http_code}' "$S/")" "2 200"
expect "h1 over tls" "$(curl_ -k --http1.1 -o "$null" -w '%{http_version} %{http_code}' "$S/")" "1.1 200"
need h2 expect "h2 big" "$(curl_ -k --http2 "$S/big.txt" | wc -c | tr -d ' ')" "200000"
need h2 expect "h2 proxy" "$(curl_ -k --http2 "$S/api/z" | sed 's/.*"name":"\([^"]*\)".*/\1/')" "one"
# Each Set-Cookie of a backend arrives as a field of its own.
expect "h1 cookies" "$(curl_ -k --http1.1 -i "$S/api/cookies" | tr -d '\r' | grep -E '^(HTTP|set-cookie)' | tr '\n' ' ')" "HTTP/1.1 200 OK set-cookie: a=1 set-cookie: b=2 "
need h2 expect "h2 cookies" "$(curl_ -k --http2 -i "$S/api/cookies" | tr -d '\r' | grep -E '^(HTTP|set-cookie)' | tr '\n' ' ')" "HTTP/2 200  set-cookie: a=1 set-cookie: b=2 "
# Two streams on one connection: the quick one is answered while the slow one waits on its backend.
need h2 expect "h2 streams side by side" "$(curl_ -k --http2 --parallel --parallel-max 2 -o "$null" -o "$null" -w '%{url_effective} %{num_connects}\n' "$S/api/slow" "$S/api/z" | awk '{ sub(/.*\//, "", $1); printf "%s ", $1; n += $2 } END { print n }')" "z slow 1"
for _ in $(seq 50); do echo | openssl s_client -connect "127.0.0.1:$https" -servername ocsp.test -status 2> /dev/null | grep -q 'Cert Status: good' && break; sleep 0.1; done
expect "ocsp stapling" "$(echo | openssl s_client -connect "127.0.0.1:$https" -servername ocsp.test -status 2> /dev/null | grep -o 'Cert Status: good')" "Cert Status: good"
expect "sni" "$(curl_ -k --resolve "other.test:$https:127.0.0.1" "https://other.test:$https/sub/")" "sub"
expect "unknown host" "$(code -k --resolve "nope.test:$https:127.0.0.1" "https://nope.test:$https/")" "421"
expect "hsts" "$(curl_ -k -I "$S/" | tr -d '\r' | grep -i '^strict-transport-security:' | cut -d' ' -f2)" "max-age=2592000"

# A WebSocket over TLS (the tunnel that polls), with a raw client.
if [ -n "$tls_python" ]; then
    got="$("$tls_python" - "$https" <<'PY'
import base64, os, socket, ssl, struct, sys
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
s = ctx.wrap_socket(socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5), server_hostname="localhost")
key = base64.b64encode(os.urandom(16)).decode()
s.sendall(("GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
           "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\n\r\n" % key).encode())
buf = b""
while b"\r\n\r\n" not in buf:
    buf += s.recv(4096)
head, buf = buf.split(b"\r\n\r\n", 1)
out = [head.split(b"\r\n")[0].decode()]
for i in range(2):
    msg = ("t%d" % i).encode(); mask = os.urandom(4)
    s.sendall(bytes([0x81, 0x80 | len(msg)]) + mask + bytes(b ^ mask[j % 4] for j, b in enumerate(msg)))
    while len(buf) < 2 or len(buf) < 2 + buf[1]:
        buf += s.recv(4096)
    n = buf[1]; out.append(buf[2:2 + n].decode()); buf = buf[2 + n:]
print(" | ".join(out))
PY
)"
    expect "websocket over tls" "$got" "HTTP/1.1 101 Switching Protocols | one: t0 | one: t1"
else
    echo "e2e: skipped websocket over tls (no python3 with TLS 1.3)"
fi

# FastCGI: scripts, PATH_INFO, a front controller, static files.
P="http://127.0.0.1:$php"
fcv() { curl_ "$@" | grep -E "^$FCV=" | cut -d= -f2-; }
expect "fastcgi index" "$(FCV=SCRIPT_NAME fcv "$P/")" "/index.php"
expect "fastcgi path info" "$(curl_ "$P/info.php/extra?x=1" | grep -E '^(SCRIPT_NAME|PATH_INFO|QUERY_STRING)=' | tr '\n' ' ')" "SCRIPT_NAME=/info.php PATH_INFO=/extra QUERY_STRING=x=1 "
expect "fastcgi front controller" "$(curl_ "$P/pretty/url" | grep -E '^(SCRIPT_NAME|REQUEST_URI)=' | tr '\n' ' ')" "SCRIPT_NAME=/index.php REQUEST_URI=/pretty/url "
expect "fastcgi directory index" "$(FCV=SCRIPT_NAME fcv "$P/blog/")" "/blog/index.php"
expect "fastcgi post" "$(curl_ -d hello "$P/info.php" | grep -E '^(REQUEST_METHOD|BODY)=' | tr '\n' ' ')" "REQUEST_METHOD=POST BODY=hello "
expect "fastcgi script file" "$(FCV=SCRIPT_FILENAME fcv "$P/info.php")" "$work/php/info.php"
expect "fastcgi param" "$(FCV=APP_ENV fcv "$P/")" "test"
expect "fastcgi httpoxy" "$(FCV=HTTP_PROXY fcv -H 'Proxy: http://evil.test' "$P/")" ""
expect "fastcgi static" "$(curl_ "$P/style.css")" "body { }"
expect "fastcgi hidden" "$(curl_ "$P/.env" | grep -c secret)" "0"
expect "fastcgi location" "$(curl_ -o "$null" -w '%{http_code} %{redirect_url}' "$P/redirect.php")" "302 $P/elsewhere"
expect "fastcgi status" "$(curl_ -w ' %{http_code}' "$P/missing.php")" "no such page 404"
expect "fastcgi big" "$(curl_ "$P/big.php" | wc -c | tr -d ' ')" "100000"
SG="http://127.0.0.1:$php/s"; UG="http://127.0.0.1:$php/u"
expect "scgi vars" "$(curl_ -H 'X-Twice: a' -H 'X-Twice: b' "$SG/app/x?q=1" | grep -E '^(SCRIPT_NAME|QUERY_STRING|SCGI_SEEN|APP_ENV|HTTP_X_TWICE)=' | tr '\n' ' ')" "SCRIPT_NAME=/s/app/x QUERY_STRING=q=1 APP_ENV=scgi SCGI_SEEN=1 HTTP_X_TWICE=a, b "
expect "scgi post" "$(curl_ -d hello "$SG/" | grep -E '^BODY=')" "BODY=hello"
expect "scgi status" "$(curl_ -w ' %{http_code}' "$SG/missing.php")" "no such page 404"
expect "scgi big" "$(curl_ "$SG/big.php" | wc -c | tr -d ' ')" "100000"
expect "uwsgi post" "$(curl_ -d hello "$UG/u?x=2" | grep -E '^(REQUEST_METHOD|QUERY_STRING|BODY)=' | tr '\n' ' ')" "QUERY_STRING=x=2 REQUEST_METHOD=POST BODY=hello "
expect "uwsgi status" "$(curl_ -w ' %{http_code}' "$UG/missing.php")" "no such page 404"
expect "breaker closed" "$(curl_ -o "$null" -w '%{http_code} ' "http://127.0.0.1:$php/broken/1"; curl_ -o "$null" -w '%{http_code}' "http://127.0.0.1:$php/broken/2")" "502 502"
expect "breaker open" "$(curl_ -o "$null" -w '%{http_code}' "http://127.0.0.1:$php/broken/3")" "503"
expect "502 reason logged" "$(grep -cE "allium: (backend .*:$dead: |proxy .*no backend is up)" "$work/allium.err" | sed 's/^[1-9][0-9]*$/yes/')" "yes"
expect "502 reason logged once" "$(grep "allium: backend .*:$dead: " "$work/allium.err" | sort | uniq -d | wc -l | tr -d ' ')" "0"
expect "breaker retry-after" "$(curl_ -D - -o "$null" "http://127.0.0.1:$php/broken/4" | grep -ic '^retry-after: [0-9]')" "1"
expect "uwsgi big" "$(curl_ "$UG/big.php" | wc -c | tr -d ' ')" "100000"

# Tracing: a caller's trace goes on to the backend with Allium's span, and
# the spans reach the collector (backend two).
T=4bf92f3577b34da6a3ce929d0e0e4736
tp="$(curl_ -H "traceparent: 00-$T-00f067aa0ba902b7-01" "$H/one/tp")"
expect "trace continues" "$(echo "$tp" | cut -d- -f1,2,4)" "00-$T-01"
expect "trace new span" "$([ "$(echo "$tp" | cut -d- -f3)" != 00f067aa0ba902b7 ] && echo yes)" "yes"
curl_ -o "$null" -H "traceparent: 00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-00f067aa0ba902b7-00" "$H/one/tp"
for _ in $(seq 60); do grep -q "$T" "$work/traces.jsonl" 2>/dev/null && break; sleep 0.1; done
expect "trace exported" "$(grep -o "\"traceId\":\"$T\",\"spanId\":\"[0-9a-f]*\",\"parentSpanId\":\"00f067aa0ba902b7\"" "$work/traces.jsonl" | wc -l | tr -d ' ')" "1"
expect "unsampled not exported" "$(grep -c aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$work/traces.jsonl")" "0"

# Sticky sessions: the cookie from the first reply keeps the backend.
first="$(curl_ -c "$work/jar" "$H/sticky/x" | grep -o '"name":"[a-z]*"')"
names="$(for _ in 1 2 3 4; do curl_ -b "$work/jar" "$H/sticky/x" | grep -o '"name":"[a-z]*"'; done | sort -u)"
expect "sticky cookie set" "$(grep -c 'srv' "$work/jar")" "1"
expect "sticky keeps the backend" "$names" "$first"

# Mirroring: the copy reaches backend two (its collector path), the client
# gets backend one's reply.
expect "mirror reply" "$(curl_ -X POST -d '{"mirrored":"yes"}' "$H/mirror/v1/traces" | grep -o '"name":"[a-z]*"')" '"name":"one"'
for _ in $(seq 50); do grep -q '"mirrored":"yes"' "$work/traces.jsonl" 2>/dev/null && break; sleep 0.1; done
expect "mirror copy" "$(grep -c '"mirrored":"yes"' "$work/traces.jsonl")" "1"

# Connection reuse: two requests in a row reach the backend over one connection.
c1="$(curl_ "$H/one/conn")"; c2="$(curl_ "$H/one/conn")"
expect "backend connection reused" "$([ -n "$c1" ] && [ "$c1" = "$c2" ] && echo yes)" "yes"

# PROXY protocol to the backend: the client's address and Allium's.
expect "proxy protocol" "$(curl_ "$H/pp/proxied" | sed 's/ [0-9]* [0-9]*$//')" "PROXY TCP4 127.0.0.1 127.0.0.1"
# Version 2, sent to a stream block that reads it and passes it on as v1.
expect "proxy protocol v2" "$(curl_ "$H/pp2/proxied" | cut -d' ' -f1-3)" "PROXY TCP4 127.0.0.1"

# Stream blocks: TCP proxying, TLS termination, PROXY protocol both ways.
expect "stream" "$(curl_ "http://127.0.0.1:$st1/x" | grep -o '"name":"[a-z]*"')" '"name":"one"'
# The backend keeps the connection open, so read the body by its length: the
# bash that macOS ships drops a partial line when a read times out. (A function,
# because that bash also can't parse `case` inside `$( )`.)
reply_body() { # FD
    local line len=0
    while IFS= read -r -t 5 line <&"$1"; do
        line="${line%$'\r'}"
        [ -n "$line" ] || break
        case "$line" in content-length:*) len="${line##* }" ;; esac
    done
    IFS= read -r -t 5 -n "$len" line <&"$1"
    printf '%s\n' "$line"
}
got="$(exec 3<>"/dev/tcp/127.0.0.1/$st2"; printf 'PROXY TCP4 198.51.100.7 10.0.0.1 40000 5432\r\nGET /proxied HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' >&3; reply_body 3)"
expect "stream proxy protocol" "$(echo "$got" | cut -d' ' -f1-3,5)" "PROXY TCP4 198.51.100.7 40000"
# A site that reads PROXY headers takes the client's address from them,
# version 1 or 2, and drops a connection that starts without one.
pp_get() { # HEADER-PRINTF-FORMAT
    exec 3<>"/dev/tcp/127.0.0.1/$ppp"
    printf "$1"'GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' >&3
    last=""; while IFS= read -r -t 5 line <&3 || { [ -n "$line" ] && last="$line"; false; }; do last="$line"; done
    exec 3<&-
    printf '%s\n' "$last"
}
expect "site proxy protocol v1" "$(pp_get 'PROXY TCP4 198.51.100.7 10.0.0.1 40000 80\r\n')" "198.51.100.7"
expect "site proxy protocol v2" "$(pp_get '\r\n\r\n\x00\r\nQUIT\n\x21\x11\x00\x0c\xcb\x00\x71\x09\x0a\x00\x00\x01\x9c\x40\x00\x50')" "203.0.113.9"
need h2 expect "site proxy protocol h2c" "$(curl_ --http2-prior-knowledge --haproxy-clientip 198.51.100.8 "http://127.0.0.1:$ppp/")" "198.51.100.8"
expect "site proxy protocol missing" "$(code "http://127.0.0.1:$ppp/")" "000"
# A PROXY header in clear text, then the TLS handshake (nginx `listen ...
# ssl proxy_protocol`), on a site over HTTP/1.1 and HTTP/2 and on a stream.
P="https://localhost:$ppt/"
expect "tls proxy protocol" "$(curl_ --http1.1 --haproxy-clientip 198.51.100.9 --cacert "$work/cert.pem" --resolve "localhost:$ppt:127.0.0.1" "$P")" "198.51.100.9"
need h2 need pem expect "tls proxy protocol h2" "$(curl_ --http2 --haproxy-clientip 198.51.100.10 --cacert "$work/cert.pem" --resolve "localhost:$ppt:127.0.0.1" -w ' %{http_version}' "$P")" "198.51.100.10 2"
expect "tls proxy protocol missing" "$(code --cacert "$work/cert.pem" --resolve "localhost:$ppt:127.0.0.1" "$P")" "000"
expect "stream tls proxy protocol" "$(curl_ --haproxy-clientip 198.51.100.11 --cacert "$work/cert.pem" --resolve "localhost:$st7:127.0.0.1" "https://localhost:$st7/x" | grep -o '"name":"[a-z]*"')" '"name":"one"'
expect "stream tls" "$(curl_ --cacert "$work/cert.pem" --resolve "localhost:$st3:127.0.0.1" "https://localhost:$st3/x" | grep -o '"name":"[a-z]*"')" '"name":"one"'
expect "stream deny" "$(curl_ -o "$null" -w '%{http_code}' "http://127.0.0.1:$st4/x")" "000"

# Client certificates (client_ca).
M="https://localhost:$mtls/"
need pem expect "mtls with a certificate" "$(curl_ --cacert "$work/cert.pem" --cert "$work/client.pem" --key "$work/client.key" --resolve "localhost:$mtls:127.0.0.1" "$M")" "hi tester"
expect "mtls without one" "$(curl_ -o "$null" -w '%{http_code}' --cacert "$work/cert.pem" --resolve "localhost:$mtls:127.0.0.1" "$M")" "000"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$work/rogue.key" -out "$work/rogue.pem" -days 2 -subj /CN=rogue 2>/dev/null
expect "mtls with a stranger's" "$(curl_ -o "$null" -w '%{http_code}' --cacert "$work/cert.pem" --cert "$work/rogue.pem" --key "$work/rogue.key" --resolve "localhost:$mtls:127.0.0.1" "$M")" "000"

# The local CA: local names by default, and `tls internal`.
R="$work/data/pki/local/root.crt"
expect "local ca root" "$(test -s "$R" && echo yes)" "yes"
need pem expect "local ca name" "$(curl_ --cacert "$R" --resolve "app.localhost:$lca:127.0.0.1" "https://app.localhost:$lca/")" "local"
need pem expect "local ca address" "$(curl_ --cacert "$R" "https://127.0.0.1:$lca/")" "local"
need pem expect "tls internal" "$(curl_ --cacert "$R" --resolve "intra.example.com:$lca:127.0.0.1" "https://intra.example.com:$lca/")" "intra"
expect "local ca untrusted" "$(curl_ -o "$null" -w '%{http_code}' --resolve "app.localhost:$lca:127.0.0.1" "https://app.localhost:$lca/")" "000"

# Prometheus metrics.
curl_ "http://127.0.0.1:$mport/metrics" > "$work/metrics.txt"
expect "metrics teapot" "$(grep -c "^allium_requests_total{site=\":$http\",code=\"418\"} 1\$" "$work/metrics.txt")" "1"
expect "metrics histogram" "$(grep -c "^allium_request_duration_seconds_count{site=\":$http\"}" "$work/metrics.txt")" "1"
expect "metrics backend" "$(grep -c "^allium_upstream_up{backend=\"http://127.0.0.1:$b1\"} 1\$" "$work/metrics.txt")" "1"
expect "metrics build" "$(grep -c '^allium_build_info{' "$work/metrics.txt")" "1"
expect "metrics 404" "$(code "http://127.0.0.1:$mport/other")" "404"

# Access log.
expect "access log" "$(grep -c '"uri":"/teapot"' "$work/logs/access.log" 2>/dev/null)" "1"

# The admin API.
A="http://127.0.0.1:$aport"
expect "admin status" "$(curl_ "$A/status" | grep -o '"config_id":1')" '"config_id":1'
expect "admin config json" "$(curl_ "$A/config" | grep -c '"sites"')" "1"
expect "admin host check" "$(code -H 'Host: evil.example' "$A/status")" "403"
expect "admin origin check" "$(code -H 'Origin: http://evil.example' "$A/status")" "403"
sed 's/short and stout/tall and wide/' "$work/allium.conf" > "$work/new.conf"
expect "admin dry run" "$(curl_ -X POST --data-binary @"$work/new.conf" "$A/config?dry_run=1" | grep -o '"applied":false.*"+ *respond 418 \\"tall and wide\\""' | wc -l | tr -d ' ')" "1"
expect "admin dry run changes nothing" "$(curl_ "$H/teapot")" "short and stout"
expect "admin apply" "$(admin_ -X POST --data-binary @"$work/new.conf" "$A/config" | grep -o '"id":2')" '"id":2'
expect "admin applied" "$(curl_ "$H/teapot")" "tall and wide"
expect "admin bad config" "$(printf 'example.com\n    nonsense 1\n' | code -X POST --data-binary @- "$A/config")" "400"
expect "admin history" "$(curl_ "$A/history" | grep -o '"source":"[a-z]*"' | paste -sd, -)" '"source":"start","source":"api"'
expect "admin rollback" "$(admin_ -X POST "$A/rollback/1" | grep -o '"id":3')" '"id":3'
expect "admin rolled back" "$(curl_ "$H/teapot")" "short and stout"
# The configuration as JSON: the whole model, sent back as a dry run, is
# written out and read again without a problem.
curl_ "$A/config" > "$work/model.json"
expect "admin json config" "$(admin_ -X POST --data-binary @"$work/model.json" "$A/config?dry_run=1" | grep -o '"ok":true')" '"ok":true'
# One block at a time: a site added, read back, changed and removed.
expect "admin put site" "$(printf 'http://patched.test:%s\n    respond 200 "patched"\n' "$http" | admin_ -X PUT --data-binary @- "$A/config/sites/patched.test" | grep -o '"applied":true')" '"applied":true'
expect "admin put served" "$(curl_ -H 'Host: patched.test' "$H/")" "patched"
expect "admin get block" "$(curl_ "$A/config/sites/patched.test" | grep -o '"respond"')" '"respond"'
expect "admin put wrong key" "$(printf 'http://other.test:%s\n    respond 200\n' "$http" | code -X PUT --data-binary @- "$A/config/sites/patched.test")" "400"
expect "admin delete site" "$(code -X DELETE "$A/config/sites/patched.test") $(code -X DELETE "$A/config/sites/patched.test")" "200 404"
expect "admin deleted" "$(curl_ -H 'Host: patched.test' "$H/" | grep -c patched)" "0"
expect "admin purge" "$(curl_ -X POST -d '{"prefix":""}' "$A/cache/purge" | grep -c '"purged"')" "1"
expect "admin dashboard" "$(curl_ "$A/" | grep -c '<title>Allium</title>') $(curl_ -D - -o "$null" "$A/" | grep -ic '^x-frame-options: DENY')" "1 1"
expect "admin metrics" "$(curl_ "$A/metrics" | grep -c '^allium_build_info{')" "1"

# watch on: saving the file reloads it.
sed -i.bak 's/short and stout/saved and seen/' "$work/allium.conf"
for _ in $(seq 50); do [ "$(curl_ "$H/teapot")" = "saved and seen" ] && break; sleep 0.1; done
expect "watch reloads" "$(curl_ "$H/teapot")" "saved and seen"
expect "watch history" "$(curl_ "$A/history" | grep -o '"source":"reload"' | head -n 1)" '"source":"reload"'
expect "allium reload" "$(.build/allium reload "$work/allium.conf")" "allium: reloaded $work/allium.conf"

# max_connections per_ip: one connection held open fills a limit of one per
# address (the overall limit shares the same code).
mport2=$((base + 15))
printf 'global\n    bind 127.0.0.1\n    max_connections 100 per_ip 1\n\n:%s\n    respond 200 "m"\n' "$mport2" > "$work/max.conf"
.build/allium run "$work/max.conf" 2>/dev/null & pids+=($!)
for _ in $(seq 50); do curl_ -o "$null" "http://127.0.0.1:$mport2/" && break; sleep 0.1; done
exec 7<>"/dev/tcp/127.0.0.1/$mport2"
sleep 0.2
expect "max_connections per ip full" "$(code "http://127.0.0.1:$mport2/")" "000"
exec 7>&-
sleep 0.3
expect "max_connections per ip freed" "$(curl_ "http://127.0.0.1:$mport2/")" "m"

# SNI passthrough: TLS goes through undecrypted to the HTTPS site.
expect "sni passthrough" "$(curl_ --cacert "$work/cert.pem" --resolve "localhost:$st6:127.0.0.1" "https://localhost:$st6/")" "<h1>home</h1>"
expect "sni no match" "$(curl_ -k -o "$null" -w '%{http_code}' --resolve "nomatch.test:$st6:127.0.0.1" "https://nomatch.test:$st6/")" "000"

# health tcp on a stream: the backend nobody listens on is marked down.
for _ in $(seq 30); do curl_ "http://127.0.0.1:$mport/metrics" | grep -q "allium_upstream_up{backend=\"http://127.0.0.1:$dead\"} 0" && break; sleep 0.1; done
expect "health tcp down" "$(curl_ "http://127.0.0.1:$mport/metrics" | grep -c "allium_upstream_up{backend=\"http://127.0.0.1:$dead\"} 0")" "1"
expect "health tcp up" "$(curl_ "http://127.0.0.1:$mport/metrics" | grep -c "allium_upstream_up{backend=\"http://127.0.0.1:$b1\"} 1")" "1"
expect "stream skips the down backend" "$(for _ in 1 2 3; do curl_ "http://127.0.0.1:$st5/x" | grep -o '"name":"[a-z]*"'; done | sort -u)" '"name":"one"'

# user: root binds, then runs on as another user (only when run as root).
uport=$((base + 14))
printf 'global\n    bind 127.0.0.1\n    user no-such-user\n\n:%s\n    respond 200 "u"\n' "$uport" > "$work/user.conf"
expect "user unknown" "$(.build/allium run "$work/user.conf" 2>&1 >/dev/null | grep -c 'allium: user no-such-user')" "1"
if [ "$(id -u)" = 0 ] && id nobody >/dev/null 2>&1; then
    sed -i.bak 's/no-such-user/nobody/' "$work/user.conf"
    .build/allium run "$work/user.conf" 2>/dev/null & upid=$!; pids+=($upid)
    for _ in $(seq 50); do curl_ -o "$null" "http://127.0.0.1:$uport/" && break; sleep 0.1; done
    expect "user drops root" "$(curl_ "http://127.0.0.1:$uport/") $(ps -o user= -p "$upid" | tr -d ' ')" "u nobody"
fi

# UDP streams: a second server relays datagrams; each client address is a
# session that keeps its backend, and sessions are balanced.
if command -v python3 >/dev/null; then
    ud=$((base + 24)); ue1=$((base + 25)); ue2=$((base + 26))
    udp_echo() { exec python3 -c 'import socket,sys
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(("127.0.0.1",int(sys.argv[1])))
while True:
    d,a=s.recvfrom(65535); s.sendto(sys.argv[2].encode()+b":"+d,a)' "$1" "$2"; }
    udp_echo "$ue1" one & pids+=($!)
    udp_echo "$ue2" two & pids+=($!)
    printf 'stream 127.0.0.1:%s\n    protocol udp\n    idle_timeout 5s\n    deny 10.0.0.0/8\n    proxy -> 127.0.0.1:%s, 127.0.0.1:%s\n' "$ud" "$ue1" "$ue2" > "$work/udp.conf"
    .build/allium run "$work/udp.conf" 2>>"$work/allium.err" & pids+=($!)
    sleep 1
    got="$(python3 - "$ud" <<'PY'
import socket, sys
port = int(sys.argv[1])
out = []
for k in range(2):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    seen = []
    for i in range(2):
        s.sendto(b"ping", ("127.0.0.1", port))
        try:
            seen.append(s.recvfrom(100)[0].decode())
        except OSError:
            seen.append("timeout")
    out.append(",".join(seen))
print(" ".join(out))
PY
)"
    case "$got" in
        "one:ping,one:ping two:ping,two:ping"|"two:ping,two:ping one:ping,one:ping") ok=1 ;;
        *) ok=0 ;;
    esac
    expect "udp stream sessions" "$ok $got" "1 $got"
    expect "udp refuses tls" "$(printf 'stream :%s\n    protocol udp\n    tls a.pem a.key\n    proxy -> 127.0.0.1:1\n' "$ud" > "$work/udp2.conf"; .build/allium run "$work/udp2.conf" 2>&1 | grep -c 'is for TCP streams')" "1"
fi

# gRPC health checks, in a second server (its checks run in tasks of their
# own): a backend whose health service answers SERVING takes calls, and one
# asked about a service it doesn't serve is marked down.
gh1=$((base + 27)); gh2=$((base + 28))
printf 'upstream sick\n    server grpc://127.0.0.1:%s\n    health grpc service no.Such every 1s\n\n:%s\n    http2 on\n    proxy -> grpc://127.0.0.1:%s\n        health grpc service echo.Echo every 1s\n\n:%s\n    http2 on\n    proxy -> sick\n' "$gr" "$gh1" "$gr" "$gh2" > "$work/ghealth.conf"
.build/allium run "$work/ghealth.conf" 2>>"$work/allium.err" & pids+=($!)
sleep 2.5
expect "grpc health serving" "$("$work/grpc" call "127.0.0.1:$gh1" /echo.Echo/Say hi)" "echo: hi | status OK | x-note said"
expect "grpc health not serving" "$("$work/grpc" call "127.0.0.1:$gh2" /echo.Echo/Say hi)" "status UNAVAILABLE: 502 Bad Gateway"

# Extensions: `allium build --with` compiles the sample extension in; its
# middleware answers one path and rewrites another before the proxy, and its
# provider serves a site. A plain build refuses the same configuration.
xp=$((base + 29)); xq=$((base + 30))
printf 'global\n    provider plugin greet "127.0.0.1:%s"\n\n127.0.0.1:%s\n    plugin greet big world\n    proxy -> 127.0.0.1:%s\n    /proto/*\n        proxy -> greet://db.internal:7000/zero\n' "$xq" "$xp" "$b1" > "$work/ext.conf"
expect "plain build refuses plugins" "$(.build/allium check "$work/ext.conf" 2>&1 | grep -c 'allium build --with')" "3"
if .build/allium build --src . --with tests/extensions/greet -o "$work/allium-greet" >"$work/build.log" 2>&1; then
    "$work/allium-greet" run "$work/ext.conf" 2>>"$work/allium.err" & pids+=($!)
    for _ in $(seq 50); do code "http://127.0.0.1:$xp/hello" | grep -q 200 && break; sleep 0.1; done
    expect "plugin answers" "$(curl_ "http://127.0.0.1:$xp/hello")" "hello, big world"
    expect "plugin rewrites" "$(curl_ "http://127.0.0.1:$xp/greet/me" | grep -o '"path":"[^"]*"')" '"path":"/greeted"'
    expect "plugin passes" "$(curl_ "http://127.0.0.1:$xp/other" | grep -o '"path":"[^"]*"')" '"path":"/other"'
    expect "extension protocol" "$(curl_ -d abc "http://127.0.0.1:$xp/proto/x")" "greet backend db.internal:7000/zero got POST /proto/x with 3 bytes"
    for _ in $(seq 50); do code "http://127.0.0.1:$xq/" | grep -q 200 && break; sleep 0.1; done
    expect "plugin provider" "$(curl_ "http://127.0.0.1:$xq/")" "from the greet provider"
else
    expect "allium build --with" "$(cat "$work/build.log")" "a build"
fi

# Service discovery, in a second server: SRV records name both test
# backends, and an A record the first, through a small DNS server.
dp=$((base + 31)); dq=$((base + 32))
python3 tests/e2e/dns.py "$dp" "$b1" "$b2" & pids+=($!)
printf 'upstream srv\n    discover srv _web._tcp.test resolver 127.0.0.1:%s every 1s\n\nupstream byname\n    discover dns web.test %s resolver 127.0.0.1:%s every 1s\n\n127.0.0.1:%s\n    /srv/*\n        proxy -> srv\n    /byname/*\n        proxy -> byname\n' "$dp" "$b1" "$dp" "$dq" > "$work/discover.conf"
.build/allium run "$work/discover.conf" 2>>"$work/allium.err" & pids+=($!)
for _ in $(seq 100); do code "http://127.0.0.1:$dq/srv/x" | grep -q 200 && break; sleep 0.1; done
for _ in $(seq 100); do code "http://127.0.0.1:$dq/byname/x" | grep -q 200 && break; sleep 0.1; done
names=""; for _ in 1 2 3 4; do names="$names$(curl_ "http://127.0.0.1:$dq/srv/x" | grep -o '"name":"[a-z]*"' | cut -d'"' -f4) "; done
expect "discover srv" "$(echo "$names" | tr ' ' '\n' | sort -u | tr '\n' ' ')" " one two "
expect "discover dns" "$(curl_ "http://127.0.0.1:$dq/byname/x" | grep -o '"name":"[a-z]*"')" '"name":"one"'

# error_log: a second server writes its notes to a file, and a reload
# after the file is renamed (log rotation) starts a new one.
eq=$((base + 33))
# It also has a TLS port with `ciphers`: the server's order wins.
ec=$((base + 34))
# Windows has no SIGHUP: there the reloads go through the admin API
# (`allium reload`), and a log in use can't be renamed, so no rotation.
ea=$((base + 46))
errconf() { printf 'global\n    error_log %s/%s level %s\n%s\n127.0.0.1:%s\n    respond 200 "logged"\n\nhttps://localhost:%s\n    tls\n        cert %s/cert.pem\n        key %s/key.pem\n        ciphers TLS_AES_256_GCM_SHA384, TLS_AES_128_GCM_SHA256\n    respond 200 "ciphered"\n' "$work" "$1" "$2" "${windows:+    admin 127.0.0.1:$ea
}" "$eq" "$ec" "$work" "$work" > "$work/errlog.conf"; }
errreload() { if [ -n "$windows" ]; then .build/allium reload "$work/errlog.conf" >/dev/null; else kill -HUP "$epid"; fi; }
errconf error.log info
.build/allium run "$work/errlog.conf" 2>>"$work/allium.err" & epid=$!; pids+=($epid)
for _ in $(seq 100); do code "http://127.0.0.1:$eq/" | grep -q 200 && break; sleep 0.1; done
expect "ciphers order" "$(echo | openssl s_client -connect "127.0.0.1:$ec" -servername localhost -tls1_3 -ciphersuites TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384 2>/dev/null | grep -o 'Cipher is [A-Z0-9_]*' | head -1)" "Cipher is TLS_AES_256_GCM_SHA384"
expect "ciphers refuse" "$(echo | openssl s_client -connect "127.0.0.1:$ec" -servername localhost -tls1_3 -ciphersuites TLS_CHACHA20_POLY1305_SHA256 2>&1 | grep -c 'Cipher is TLS_CHACHA20')" "0"
expect "error_log file" "$(grep -c 'allium: serving' "$work/error.log")" "1"
if [ -n "$windows" ]; then
    errreload
    expect "error_log reload" "$(grep -c 'allium: reloaded' "$work/error.log")" "1"
else
    mv "$work/error.log" "$work/error.log.1"
    errreload
    for _ in $(seq 50); do [ -s "$work/error.log" ] && break; sleep 0.1; done
    expect "error_log reopened" "$(grep -c 'allium: reloaded' "$work/error.log") $(grep -c reloaded "$work/error.log.1")" "1 0"
fi
errconf quiet.log warn
errreload
for _ in $(seq 50); do [ -e "$work/quiet.log" ] && break; sleep 0.1; done
sleep 0.3
expect "error_log level" "$(wc -c < "$work/quiet.log" | tr -d ' ')" "0"
kill "$epid"

# Unix sockets: a backend, a health check and the Docker provider reach a
# server on a socket file.
# The socket server is Python's, which has no AF_UNIX on Windows: those
# checks need it, the admin API and `allium reload` over a socket do not.
unix_py=""; python3 -c 'import socket; socket.AF_UNIX' 2>/dev/null && unix_py=1
us=$((base + 35)); sockdir="$work"
if [ -n "$unix_py" ]; then
    python3 tests/e2e/unixhttp.py "$sockdir/api.sock" "http://dock.test:$us" "$b1" & pids+=($!)
    for _ in $(seq 50); do [ -S "$sockdir/api.sock" ] && break; sleep 0.1; done
fi
printf 'global\n    admin unix:%s/admin.sock\n    provider docker unix:%s/api.sock every 1s\n\nupstream sock\n    server unix:%s/api.sock\n    health /up every 1s\n\nhttp://127.0.0.1:%s\n    /sock/*\n        proxy -> sock\n' "$sockdir" "$sockdir" "$sockdir" "$us" > "$work/unix.conf"
.build/allium run "$work/unix.conf" 2>>"$work/allium.err" & upid=$!; pids+=($upid)
for _ in $(seq 100); do [ -e "$sockdir/admin.sock" ] && break; sleep 0.1; done
[ -n "$unix_py" ] && for _ in $(seq 100); do code "http://127.0.0.1:$us/sock/x" | grep -q 200 && break; sleep 0.1; done
[ -n "$unix_py" ] && expect "unix backend" "$(curl_ "http://127.0.0.1:$us/sock/x?y=1" | grep -o '"path": "[^"]*"')" '"path": "/sock/x?y=1"'
[ -n "$unix_py" ] && for _ in $(seq 100); do code -H 'Host: dock.test' "http://127.0.0.1:$us/" | grep -q 200 && break; sleep 0.1; done
[ -n "$unix_py" ] && expect "docker over its socket" "$(curl_ -H 'Host: dock.test' "http://127.0.0.1:$us/x" | grep -o '"name":"[a-z]*"')" '"name":"one"'
expect "admin over a socket" "$(curl_ --unix-socket "$sockdir/admin.sock" http://localhost/history | grep -c '"source":"start"') $(code --unix-socket "$sockdir/admin.sock" http://evil.test/history)" "1 403"
expect "allium reload over a socket" "$(.build/allium reload "$work/unix.conf")" "allium: reloaded $work/unix.conf"
kill "$upid"

# TLS to backends: an upstream that trusts the test CA and checks the name
# `localhost`, a proxy that checks against the system's roots (and fails),
# one with `tls_verify off`, and gRPC over TLS (grpcs).
tb=$((base + 36))
cat > "$work/btls.conf" <<BTLS
upstream good
    server https://127.0.0.1:$https
    tls_ca $work/cert.pem
    tls_server_name localhost

:$tb
    http2 on
    /api/good/*
        proxy -> good
    /api/strict/*
        proxy -> https://127.0.0.1:$https
    /api/loose/*
        proxy -> https://127.0.0.1:$https
            tls_verify off
    /echo.Echo/*
        proxy -> grpcs://127.0.0.1:$https
            tls_ca $work/cert.pem
            tls_server_name localhost
            header_up Host localhost
    /pp/*
        proxy -> 127.0.0.1:$b1
            proxy_protocol on
            strip_prefix /pp
BTLS
.build/allium run "$work/btls.conf" 2>>"$work/allium.err" & tpid=$!; pids+=($tpid)
TH="Host: localhost:$https"
for _ in $(seq 100); do code -H "$TH" "http://127.0.0.1:$tb/api/loose/x" | grep -q 200 && break; sleep 0.1; done
expect "backend tls with tls_ca" "$(curl_ -H "$TH" "http://127.0.0.1:$tb/api/good/x" | sed 's/.*"path":"\([^"]*\)".*/\1/')" "/api/good/x"
expect "backend tls verified" "$(code -H "$TH" "http://127.0.0.1:$tb/api/strict/x")" "502"
expect "backend tls_verify off" "$(curl_ -H "$TH" "http://127.0.0.1:$tb/api/loose/x" | sed 's/.*"path":"\([^"]*\)".*/\1/')" "/api/loose/x"
# With no `bind`, the PROXY header names the address the client reached.
expect "proxy protocol local address" "$(curl_ "http://127.0.0.1:$tb/pp/proxied" | cut -d' ' -f1-4,6)" "PROXY TCP4 127.0.0.1 127.0.0.1 $tb"
expect "grpcs backend" "$("$work/grpc" call "127.0.0.1:$tb" /echo.Echo/Say hi)" "echo: hi | status OK | x-note said"
kill "$tpid"

# On-demand certificates: a name the ask endpoint allows gets its own
# certificate from the local CA at its first handshake; one it refuses
# doesn't.
od=$((base + 37)); oa=$((base + 38))
python3 -c "
import http.server as h, urllib.parse as u, sys
class A(h.BaseHTTPRequestHandler):
    def do_GET(s):
        d = u.parse_qs(u.urlparse(s.path).query).get('domain', [''])[0]
        s.send_response(200 if d.startswith('shop') else 403); s.end_headers()
    def log_message(s, *a): pass
h.HTTPServer(('127.0.0.1', int(sys.argv[1])), A).serve_forever()" "$oa" & pids+=($!)
# The ask server must answer before the first handshake: a name whose ask
# fails waits DEMAND_RETRY_MS before it is asked again.
for _ in $(seq 100); do code "http://127.0.0.1:$oa/check?domain=shop" | grep -q 200 && break; sleep 0.1; done
printf 'global\n    storage %s/odata\n\n:%s\n    tls internal\n        on_demand on\n        ask http://127.0.0.1:%s/check\n    respond 200 "hello {host}"\n' "$work" "$od" "$oa" > "$work/od.conf"
.build/allium run "$work/od.conf" 2>"$work/od.err" & opid=$!; pids+=($opid)
for _ in $(seq 100); do code -k "https://127.0.0.1:$od/" | grep -q 200 && break; sleep 0.1; done
expect "on-demand certificate" "$(curl_ -k --resolve "shop.test:$od:127.0.0.1" "https://shop.test:$od/")" "hello shop.test"
expect "on-demand certificate name" "$(openssl s_client -connect "127.0.0.1:$od" -servername shop.test </dev/null 2>/dev/null | openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -o 'DNS:[a-z.]*')" "DNS:shop.test"
curl -sk --max-time 2 --resolve "evil.test:$od:127.0.0.1" "https://evil.test:$od/" >/dev/null 2>&1
for _ in $(seq 30); do grep -q 'evil.test' "$work/od.err" && break; sleep 0.1; done
expect "on-demand ask refuses" "$(grep -c 'evil.test: .*refused it (403)' "$work/od.err")" "1"
kill "$opid"

# Certificates in a key-value store (storage redis): a certificate put in
# Redis by another node is served at once, and the renewal attempt (the CA
# is down) takes its cluster lock in Redis and gives it back.
if command -v redis-server > /dev/null; then
    kvp=$((base + 42))
    rc() { redis-cli -p "$rds" -a pw --no-auth-warning -n 2 "$@"; }
    kdir="edge/certs/127.0.0.1_$dead-dir/other.test"
    rc -x set "$kdir/cert.pem" < "$work/cert.pem" > /dev/null
    rc -x set "$kdir/key.pem" < "$work/key.pem" > /dev/null
    printf 'global\n    storage redis redis://:pw@127.0.0.1:%s/2 prefix edge\n    acme_ca http://127.0.0.1:%s/dir\n\nother.test:%s\n    respond 200 "from the shared store"\n' "$rds" "$dead" "$kvp" > "$work/kv.conf"
    .build/allium run "$work/kv.conf" 2>"$work/kv.err" & kpid=$!; pids+=($kpid)
    for _ in $(seq 100); do code -k --resolve "other.test:$kvp:127.0.0.1" "https://other.test:$kvp/" | grep -q 200 && break; sleep 0.1; done
    expect "certificate from redis" "$(curl_ -k --resolve "other.test:$kvp:127.0.0.1" "https://other.test:$kvp/")" "from the shared store"
    for _ in $(seq 100); do grep -q 'certificate for other.test' "$work/kv.err" && break; sleep 0.1; done
    expect "redis storage lock given back" "$(rc --scan --pattern 'edge/locks/*' | wc -l | tr -d ' ')" "0"
    expect "redis storage account kept" "$(rc --scan --pattern 'edge/accounts/*' | grep -c account.key)" "1"
    kill "$kpid"
fi

# reuse_port: two servers open the same port, and both start.
alive() { case "$(ps -o stat= -p "$1" 2>/dev/null)" in ""|Z*) echo stopped;; *) echo running;; esac; }
rp=$((base + 39))
printf 'global\n    reuse_port on\n    backlog 1024\n\n:%s\n    respond 200 "shared"\n' "$rp" > "$work/rp.conf"
if [ -n "$windows" ]; then
    expect "reuse_port refused on Windows" "$(.build/allium run "$work/rp.conf" 2>&1 | grep -o 'Windows has no SO_REUSEPORT')" "Windows has no SO_REUSEPORT"
else
    .build/allium run "$work/rp.conf" 2>>"$work/allium.err" & r1=$!; pids+=($r1)
    .build/allium run "$work/rp.conf" 2>>"$work/allium.err" & r2=$!; pids+=($r2)
    for _ in $(seq 100); do code "http://127.0.0.1:$rp/" | grep -q 200 && break; sleep 0.1; done
    sleep 0.5
    expect "reuse_port shares a port" "$(alive "$r1") $(alive "$r2") $(curl_ "http://127.0.0.1:$rp/")" "running running shared"
    kill "$r1" "$r2"
fi

# HTTP/3: a TLS port with `http3 on` advertises it with Alt-Svc and
# answers QUIC on the same UDP port: a client Initial gets an Initial back
# (here a refusal, since RFC 9001's sample offers no h3), and an unknown
# version gets version negotiation.
hq=$((base + 40))
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    respond 200 "over tls"\n' "$hq" "$work" "$work" > "$work/h3.conf"
.build/allium run "$work/h3.conf" 2>>"$work/allium.err" & hpid=$!; pids+=($hpid)
for _ in $(seq 100); do code --cacert "$work/cert.pem" "https://localhost:$hq/" | grep -q 200 && break; sleep 0.1; done
expect "http3 alt-svc" "$(curl_ -sI --cacert "$work/cert.pem" "https://localhost:$hq/" | grep -i '^alt-svc' | tr -d '\r')" "alt-svc: h3=\":$hq\"; ma=86400"
expect "http3 quic answers" "$(python3 tests/e2e/quicping.py "$hq" | tr -d '\r' | tr '\n' ' ')" "initial initial vn "
kill "$hpid"

# The short path for small static files sends what the full path sends
# (tests/e2e/ready.py).
if command -v python3 >/dev/null; then
    rs=$((base + 48))
    mkdir -p "$work/ready/sub"
    echo home > "$work/ready/index.html"; echo sub > "$work/ready/sub/index.html"
    head -c 700 /dev/urandom > "$work/ready/a.bin"; head -c 100000 /dev/urandom > "$work/ready/large.bin"
    echo '{}' > "$work/ready/x.json"; echo no > "$work/ready/.hidden"; echo s > "$work/ready/sp ace.txt"; : > "$work/ready/empty.txt"
    {
        printf 'global\n    bind 127.0.0.1\n    metrics 127.0.0.1:%s\n' $((rs + 2))
        for i in 0 1; do
            printf ':%s\n    root %s/ready\n    files\n    http2 on\n    log %s/logs/ready%s.log format json\n' $((rs + i)) "$work" "$work" "$i"
            [ "$i" = 1 ] && echo '    compress off'
            printf '    /sub/*\n        index index.html\n'
        done
    } > "$work/ready.conf"
    .build/allium run "$work/ready.conf" 2>>"$work/allium.err" & rpid=$!; pids+=($rpid)
    for _ in $(seq 100); do code "http://127.0.0.1:$rs/" | grep -q 200 && break; sleep 0.1; done
    code "http://127.0.0.1:$((rs + 1))/" >/dev/null
    expect "short path for static files" "$(python3 tests/e2e/ready.py "$rs" $((rs + 1)) $((rs + 2)) "$work/ready" "$work/logs/ready0.log" "$work/logs/ready1.log" 2>&1 | tail -1 | cut -c1-600 | sed 's/^same [0-9]*$/same/')" "same"
    kill "$rpid"
    # The same for cache hits: right until they expire or are purged.
    expect "short path for cache hits" "$(python3 tests/e2e/ready_cache.py "$work" .build/allium $((rs + 3)) $((rs + 4)) $((rs + 5)) 2>&1 | tail -1 | cut -c1-600)" "same"
fi

# allium stop: the server finishes and exits.
expect "allium stop" "$(.build/allium stop "$work/allium.conf")" "allium: stopping"
for _ in $(seq 50); do [ "$(alive "$apid")" = stopped ] && break; sleep 0.1; done
expect "stopped" "$(alive "$apid")" "stopped"
expect "stop with no server" "$(.build/allium stop "$work/allium.conf" 2>&1 >/dev/null | grep -c 'no server answered')" "1"

note=""; [ "$skipped" -gt 0 ] && note=", $skipped skipped (this curl has no HTTP/2 or PEM support)"
echo "e2e: $pass passed, $fail failed$note"
if [ "$fail" -gt 0 ]; then echo "--- allium stderr"; cat "$work/allium.err"; exit 1; fi
