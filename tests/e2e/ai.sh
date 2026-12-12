#!/usr/bin/env bash
# End-to-end tests of the AI features (docs/ai.md): token streams passed
# through unbuffered, generation_timeout, balance queue-depth and token
# quotas, against the mock model server (tests/e2e/model.ail). No real
# model is called. Run from the repository root:
#
#   tests/e2e/ai.sh
#
# Needs curl. Prints one line per failure and a summary; exits 1 when
# anything failed.
set -uo pipefail
[ -n "${AI_TRACE:-}" ] && set -x
# On Windows (Git Bash) allium.exe needs E:/... paths in its configuration.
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
unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy
curl_() { curl --noproxy '*' -s --max-time 20 "$@"; }

mkdir -p .build
"$ail" build . -o .build/allium || { echo "ai e2e: allium does not build"; exit 1; }
"$ail" build tests/e2e/model.ail -o "$work/model" || { echo "ai e2e: the mock model does not build"; exit 1; }

base=$((20000 + RANDOM % 20000))
http=$base; m1=$((base + 1)); m2=$((base + 2)); s1=$((base + 3)); s2=$((base + 4))

cat > "$work/allium.conf" <<CONF
global
    grace 1s
    log $work/access.log format json

:$http
    /v1/*
        proxy -> 127.0.0.1:$m1
        tokens 100/min per key
    /slow/*
        proxy -> 127.0.0.1:$s1
            strip_prefix /slow
    /cut/*
        proxy -> 127.0.0.1:$s1
            strip_prefix /cut
            generation_timeout 1s
    /q/*
        proxy -> 127.0.0.1:$s1, 127.0.0.1:$s2
            strip_prefix /q
            balance queue-depth
    /c/*
        proxy -> 127.0.0.1:$m2
            strip_prefix /c
        cache
            semantic exact
            ttl 1m
    /s/*
        proxy -> 127.0.0.1:$m2
            strip_prefix /s
        cache
            semantic similar
            embeddings http://127.0.0.1:$m2/v1/embeddings
            threshold 0.9
    /tools/*
        mcp -> 127.0.0.1:$m1, 127.0.0.1:$m2
            strip_prefix /tools
            deny_tools wipe
CONF

"$work/model" m1 "127.0.0.1:$m1" & pids+=($!)
"$work/model" m2 "127.0.0.1:$m2" & pids+=($!)
"$work/model" s1 "127.0.0.1:$s1" 300 & pids+=($!)
"$work/model" s2 "127.0.0.1:$s2" 300 & pids+=($!)
.build/allium run "$work/allium.conf" 2> "$work/allium.err" & pids+=($!)
for _ in $(seq 50); do curl_ -o "$null" "http://127.0.0.1:$http/" && break; sleep 0.1; done

pass=0; fail=0
expect() { # NAME ACTUAL EXPECTED
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1: got [$2], want [$3]"; fi
}
H="http://127.0.0.1:$http"
chat() { # KEY BODY [CURL ARGS...]
    local key=$1 body=$2; shift 2
    curl_ -H "Authorization: Bearer $key" -H 'Content-Type: application/json' -d "$body" "$@" "$H/v1/chat/completions"
}

# Streaming: the first token arrives long before the last (300 ms apart).
t="$(curl_ -N -o "$work/stream" -w '%{time_starttransfer} %{time_total}' -d '{"stream":true,"max_tokens":8}' "$H/slow/v1/chat/completions")"
first=${t% *}; total=${t#* }
expect "first token unbuffered" "$(awk -v f="$first" -v t="$total" 'BEGIN{print (f < 0.6 && t > 2.0) ? "yes" : "no (" f "s of " t "s)"}')" "yes"
expect "stream complete" "$(grep -c '^data: ' "$work/stream")" "10"
h="$(curl_ -N -D - -o "$null" -H 'Accept-Encoding: gzip' -d '{"stream":true,"max_tokens":1}' "$H/slow/v1/messages" | tr -d '\r' | tr 'A-Z' 'a-z')"
expect "stream not compressed" "$(echo "$h" | grep -c '^content-encoding:')" "0"
expect "stream not buffered" "$(echo "$h" | grep '^x-accel-buffering:' | cut -d' ' -f2)" "no"

# generation_timeout cuts a reply that streams for too long (10 tokens at 300 ms).
curl_ -N -o "$work/cut" -d '{"stream":true,"max_tokens":10}' "$H/cut/v1/chat/completions"
got="$(grep -c '^data: ' "$work/cut")"
expect "generation_timeout" "$([ "$got" -ge 2 ] && [ "$got" -le 5 ] && echo cut || echo "$got events")" "cut"

# balance queue-depth: while one backend is busy with a long stream, new
# requests go to the other.
curl_ -N -D "$work/long.h" -o "$null" -d '{"stream":true,"max_tokens":12}' "$H/q/v1/chat/completions" &
long=$!
sleep 0.5
busy="$(tr -d '\r' < "$work/long.h" | awk -F': ' 'tolower($1)=="x-served-by"{print $2}')"
names="$(for i in 1 2 3 4; do curl_ -D - -o "$null" -d '{"max_tokens":1}' "$H/q/v1/chat/completions" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-served-by"{print $2}'; done | sort -u | tr '\n' ' ')"
expect "queue-depth avoids the busy backend" "$(echo "$names" | wc -w | tr -d ' ') $([ -n "$busy" ] && [ "$names" != "$busy " ] && echo other)" "1 other"
wait "$long"

# Token quotas: 100 tokens a minute per key. Each request below uses about
# 44 (the mock counts a prompt token per 4 bytes: 4, and 40 completion tokens).
b='{"max_tokens":40}'
c1="$(chat key-a "$b" -o "$null" -w '%{http_code}')"
rem="$(chat key-a "$b" -D - -o "$null" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-ratelimit-remaining-tokens"{print $2}')"
c3="$(chat key-a "$b" -o "$null" -w '%{http_code}')"
c4="$(chat key-a "$b" -o "$null" -w '%{http_code}')"
expect "quota allows" "$c1 $c3" "200 200"
expect "quota remaining" "$rem" "56"
expect "quota refuses" "$c4" "429"
expect "quota retry-after" "$(chat key-a "$b" -D - -o "$null" | tr -d '\r' | awk -F': ' 'tolower($1)=="retry-after"{print ($2 > 0) ? "set" : $2}')" "set"
expect "quota per key" "$(chat key-b "$b" -o "$null" -w '%{http_code}')" "200"
# Usage read from a stream's final event, in each style.
chat key-c '{"stream":true,"max_tokens":120}' -o "$null"
expect "quota counts chat streams" "$(chat key-c "$b" -o "$null" -w '%{http_code}')" "429"
curl_ -H 'x-api-key: key-d' -d '{"stream":true,"max_tokens":120}' -o "$null" "$H/v1/messages"
expect "quota counts messages streams" "$(curl_ -H 'x-api-key: key-d' -d "$b" -o "$null" -w '%{http_code}' "$H/v1/messages")" "429"
curl_ -H 'x-api-key: key-e' -d '{"max_tokens":120}' -o "$null" "$H/v1/generate"
expect "quota counts line streams" "$(curl_ -H 'x-api-key: key-e' -d "$b" -o "$null" -w '%{http_code}' "$H/v1/generate")" "429"

# The semantic cache. exact: the same request, however its JSON is laid out.
xc() { tr -d '\r' | awk -F': ' 'tolower($1)=="x-cache"{print $2}'; }
post() { # PATH KEY BODY [CURL ARGS...]
    local p=$1 key=$2 body=$3; shift 3
    curl_ -H "Authorization: Bearer $key" -H 'Content-Type: application/json' -d "$body" "$@" "$H$p"
}
q1='{"model":"m","messages":[{"role":"user","content":"hello there"}],"max_tokens":3}'
q2='{ "max_tokens": 3, "messages": [ {"content": "hello there", "role": "user"} ], "model": "m", "user": "x" }'
a="$(post /c/v1/chat/completions k1 "$q1" -D "$work/c1.h")"
b="$(post /c/v1/chat/completions k1 "$q2" -D "$work/c2.h")"
expect "cache miss then hit" "$(xc < "$work/c1.h") $(xc < "$work/c2.h")" "MISS HIT"
expect "cache hit body" "$([ "$a" = "$b" ] && echo same)" "same"
expect "cache per key" "$(post /c/v1/chat/completions k2 "$q1" -D - -o "$null" | xc)" "MISS"
expect "cache other text" "$(post /c/v1/chat/completions k1 "${q1/hello/goodbye}" -D - -o "$null" | xc)" "MISS"
expect "cache no-cache" "$(post /c/v1/chat/completions k1 "$q1" -H 'Cache-Control: no-cache' -D - -o "$null" | xc)" ""
s1="$(post /c/v1/chat/completions k1 '{"stream":true,"max_tokens":4}' -D "$work/s1.h")"
s2="$(post /c/v1/chat/completions k1 '{"stream":true,"max_tokens":4}' -D "$work/s2.h")"
expect "cache stream" "$(xc < "$work/s2.h") $([ "$s1" = "$s2" ] && echo same) $(echo "$s2" | grep -c '^data: ')" "HIT same 6"
# similar: the same words in another order are close enough.
post /s/v1/chat/completions k1 '{"messages":[{"role":"user","content":"tell me a joke about cats please"}]}' -o "$null"
expect "cache similar" "$(post /s/v1/chat/completions k1 '{"messages":[{"role":"user","content":"please tell me a joke about cats"}]}' -D - -o "$null" | xc)" "HIT; similar"
expect "cache not similar" "$(post /s/v1/chat/completions k1 '{"messages":[{"role":"user","content":"what is the weather in paris"}]}' -D - -o "$null" | xc)" "MISS"

# The MCP gateway (Streamable HTTP).
rpc() { # BODY [CURL ARGS...]
    local body=$1; shift
    curl_ -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$body" "$@" "$H/tools/mcp"
}
hdr() { tr -d '\r' | awk -F': ' -v n="$1" 'tolower($1)==n{print $2}'; }
rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}' -D "$work/init.h" -o "$null"
sid="$(hdr mcp-session-id < "$work/init.h")"
expect "mcp session" "$([ -n "$sid" ] && echo set)" "set"
on="$(for i in 1 2 3 4; do rpc '{"jsonrpc":"2.0","id":2,"method":"ping"}' -H "Mcp-Session-Id: $sid" -D - -o "$null" | hdr x-served-by; done | sort -u | tr '\n' ' ')"
expect "mcp session stays on its server" "$on" "${sid%-1} "
list="$(rpc '{"jsonrpc":"2.0","id":3,"method":"tools/list"}' -H "Mcp-Session-Id: $sid")"
expect "mcp tools/list filtered" "$(echo "$list" | grep -o '"name":"[a-z]*"' | tr '\n' ' ')" '"name":"echo" "name":"add" '
expect "mcp denied tool" "$(rpc '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"wipe","arguments":{}}}' -H "Mcp-Session-Id: $sid" | grep -o '"id":4,"error":{"code":-32602')" '"id":4,"error":{"code":-32602'
expect "mcp allowed tool" "$(rpc '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}' -H "Mcp-Session-Id: $sid" | grep -o 'ran echo')" "ran echo"
sse="$(rpc '{"jsonrpc":"2.0","id":6,"method":"tools/list"}' -H "Mcp-Session-Id: $sid" -H 'x-mock-sse: 1')"
expect "mcp tools/list filtered in events" "$(echo "$sse" | grep '^data: ' | grep -o '"name":"[a-z]*"' | tr '\n' ' ')" '"name":"echo" "name":"add" '
# The older SSE transport: the endpoint comes back with the route's prefix,
# and answers arrive on the stream, filtered.
curl_ -N --max-time 4 -o "$work/sse.out" "$H/tools/sse" &
ssep=$!
for _ in $(seq 40); do grep -q '^data: ' "$work/sse.out" 2>/dev/null && break; sleep 0.1; done
ep="$(grep '^data: ' "$work/sse.out" | head -1 | cut -c7-)"
expect "mcp sse endpoint" "$(echo "$ep" | cut -d'?' -f1)" "/tools/messages"
expect "mcp sse post" "$(curl_ -o "$null" -w '%{http_code}' -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":9,"method":"tools/list"}' "$H$ep")" "202"
for _ in $(seq 40); do grep -q '"id":9' "$work/sse.out" 2>/dev/null && break; sleep 0.1; done
expect "mcp sse answer filtered" "$(grep '"id":9' "$work/sse.out" | grep -o '"name":"[a-z]*"' | tr '\n' ' ')" '"name":"echo" "name":"add" '
kill "$ssep" 2>/dev/null; wait "$ssep" 2>/dev/null

# The JSON access log names MCP tools and model token counts.
sleep 0.3
expect "log mcp tool" "$(grep -c '"mcp_tool":"echo"' "$work/access.log")" "1"
expect "log tokens" "$(grep -q '"tokens_in":4,"tokens_out":40' "$work/access.log" && echo yes)" "yes"

echo "ai e2e: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then echo "--- allium stderr"; cat "$work/allium.err"; exit 1; fi
