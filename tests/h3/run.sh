#!/usr/bin/env bash
# HTTP/3 against a real client: aioquic (BSD-3-Clause, a test tool only) in
# a throwaway virtual environment asks a running Allium for a small reply,
# a static file of 2 MB, several requests at once on one connection,
# requests whose headers use the QPACK dynamic table, and a WebSocket over
# HTTP/3 (tests/h3/ws.py).
# Needs python3 with venv and network access to PyPI. Run from the
# repository root: tests/h3/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
pid=""
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT
python3 -m venv "$work/venv" > /dev/null
"$work/venv/bin/pip" install -q --disable-pip-version-check aioquic==1.9.3 > /dev/null
ail=$(tools/ail.sh --path)
"$ail" build . -o "$work/allium" > /dev/null
"$ail" build tests/e2e/backend.ail -o "$work/backend" > /dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$work/key.pem" \
    -out "$work/cert.pem" -days 2 -subj /CN=localhost -addext subjectAltName=DNS:localhost 2>/dev/null
mkdir -p "$work/www"
head -c 2000000 /dev/zero | tr '\0' 'b' > "$work/www/big.txt"
port=$(( 20000 + RANDOM % 20000 ))
back=$((port + 1))
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    /hello\n        respond 200 "hello over h3"\n    /ws\n        proxy -> 127.0.0.1:%s\n    root %s/www\n    files\n' \
    "$port" "$work" "$work" "$back" "$work" > "$work/allium.conf"
"$work/backend" one "127.0.0.1:$back" & bpid=$!
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; kill "$bpid" 2>/dev/null; rm -rf "$work"' EXIT
"$work/allium" run "$work/allium.conf" 2> "$work/allium.err" & pid=$!
sleep 1
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fail=1; fi; }
client() { timeout 60 "$work/venv/bin/python" -I tests/h3/client.py "$port" "$work/cert.pem" "$@" 2>&1 || true; }
check "small reply" "$(client /hello)" "200 13 hello over h3"
check "2 MB file" "$(client /big.txt | cut -d' ' -f1,2)" "200 2000000"
# WebSocket over HTTP/3 (RFC 9220): extended CONNECT, echoes through the
# backend, a plain request beside it, and the close handshake.
check "websocket" "$(timeout 60 "$work/venv/bin/python" -I tests/h3/ws.py "$port" "$work/cert.pem" /ws 3 2>&1 | tr '\n' ' ' || true)" \
    "extended connect 1 websocket 200 one: m0 one: m1 one: m2 page 200 hello over h3 close 8 1000 ended "
# Request bodies arrive in many DATA frames; one over 16 MiB is refused
# while it streams in.
check "POST body" "$(client --post 300000 /hello)" "200 13 hello over h3"
check "POST over 16 MiB" "$(client --post 17000000 /hello | cut -d' ' -f1)" "413"
check "four at once" "$(client /hello /hello /big.txt /missing | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 404 "
# The second round's field sections refer to entries the first round put in
# Allium's QPACK dynamic table.
qp=$(client --rounds 2 --stats /hello /hello)
check "QPACK dynamic table" "$(echo "$qp" | head -4 | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 200 "
check "QPACK encoder stream used" "$(echo "$qp" | awk '/^qpack-encoder-bytes/ { print ($2 > 1) ? "yes" : "no: " $2 }')" "yes"
if [ "$fail" = 1 ]; then echo "--- allium stderr"; cat "$work/allium.err"; exit 1; fi
echo "h3: all passed"
