#!/usr/bin/env bash
# HTTP/3 against a real client: aioquic (BSD-3-Clause, a test tool only) in
# a throwaway virtual environment asks a running Allium for a small reply,
# a static file of 2 MB, several requests at once on one connection,
# requests whose headers use the QPACK dynamic table, a WebSocket over
# HTTP/3 (tests/h3/ws.py), key updates started by the client, a client
# that moves to a new address, Retry, 0-RTT (early data on a resumed
# session, refused for a replayed ticket), and a request that is still
# running when the server stops.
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
port=$(( 20000 + RANDOM % 12000 ))
back=$((port + 1))
retry_port=$((port + 2))
early_port=$((port + 3))
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    /hello\n        respond 200 "hello over h3"\n    /ws\n        proxy -> 127.0.0.1:%s\n        log %s/ws.log format json\n    /slow\n        proxy -> 127.0.0.1:%s\n    root %s/www\n    files\n' \
    "$port" "$work" "$work" "$back" "$work" "$back" "$work" > "$work/allium.conf"
# The second port checks every new client's address with a Retry first.
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    http3_retry on\n    respond 200 "after a retry"\n' \
    "$retry_port" "$work" "$work" >> "$work/allium.conf"
# The third port takes requests in 0-RTT.
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    http3_early_data on\n    /hello\n        respond 200 "hello early"\n    /early-data\n        proxy -> 127.0.0.1:%s\n    /too-early\n        proxy -> 127.0.0.1:%s\n' \
    "$early_port" "$work" "$work" "$back" "$back" >> "$work/allium.conf"
# The fourth and fifth serve the same files, one by the short path for static
# files and one by the full path (tests/h3/ready.py).
short_port=$((port + 4)); full_port=$((port + 5)); metrics_port=$((port + 6))
mkdir -p "$work/ready/sub"
echo home > "$work/ready/index.html"; echo sub > "$work/ready/sub/index.html"
head -c 700 /dev/urandom > "$work/ready/a.bin"; head -c 100000 /dev/urandom > "$work/ready/large.bin"
echo '{}' > "$work/ready/x.json"; echo s > "$work/ready/sp ace.txt"; : > "$work/ready/empty.txt"
for p in "$short_port" "$full_port"; do
    printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    root %s/ready\n    files\n    log %s/ready%s.log format json\n' \
        "$p" "$work" "$work" "$work" "$work" "$p" >> "$work/allium.conf"
done
echo '    compress off' >> "$work/allium.conf"
printf 'global\n    metrics 127.0.0.1:%s\n' "$metrics_port" >> "$work/allium.conf"
"$work/backend" one "127.0.0.1:$back" & bpid=$!
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; kill "$bpid" 2>/dev/null; rm -rf "$work"' EXIT
"$work/allium" run "$work/allium.conf" 2> "$work/allium.err" & pid=$!
sleep 1
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fail=1; fi; }
client() { client_on "$port" "$@"; }
client_on() { local p=$1; shift; timeout 60 "$work/venv/bin/python" -I tests/h3/client.py "$p" "$work/cert.pem" "$@" 2>&1 || true; }
check "small reply" "$(client /hello)" "200 13 hello over h3"
check "2 MB file" "$(client /big.txt | cut -d' ' -f1,2)" "200 2000000"
# Path MTU discovery: on loopback the probe of 1452 bytes arrives, and the
# rest of a large reply goes in datagrams that large.
check "path MTU" "$(client --stats /big.txt | awk '/^largest-datagram/ { print $2, ($3 > 1000) ? "many" : $3 }')" "1452 many"
# WebSocket over HTTP/3 (RFC 9220): extended CONNECT, echoes through the
# backend, a plain request beside it, and the close handshake.
check "websocket" "$(timeout 60 "$work/venv/bin/python" -I tests/h3/ws.py "$port" "$work/cert.pem" /ws 3 2>&1 | tr '\n' ' ' || true)" \
    "extended connect 1 websocket 200 one: m0 one: m1 one: m2 page 200 hello over h3 close 8 1000 ended "
# Its log line comes when it ends, with the bytes sent to the client: three
# echoes of 9 bytes and a close frame of 4.
for _ in $(seq 20); do [ -s "$work/ws.log" ] && break; sleep 0.1; done
check "websocket logged" "$(python3 -c 'import json, sys
for l in open(sys.argv[1]): d = json.loads(l); print(d["uri"], d["status"], d["bytes"], d["upstream"] != "")' "$work/ws.log" 2>&1)" "/ws 200 31 True"
check "short path for static files" "$(timeout 60 "$work/venv/bin/python" -I tests/h3/ready.py "$short_port" "$full_port" "$metrics_port" \
    "$work/cert.pem" "$work/ready" "$work/ready$short_port.log" "$work/ready$full_port.log" 2>&1 | tail -1 | cut -c1-900)" "same"
# A 300 KB body arrives over many packets and is read as it comes.
check "POST body" "$(client --post 300000 /hello)" "200 13 hello over h3"
check "four at once" "$(client /hello /hello /big.txt /missing | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 404 "
# The second round's field sections refer to entries the first round put in
# Allium's QPACK dynamic table.
qp=$(client --rounds 2 --stats /hello /hello)
check "QPACK dynamic table" "$(echo "$qp" | head -4 | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 200 "
check "QPACK encoder stream used" "$(echo "$qp" | awk '/^qpack-encoder-bytes/ { print ($2 > 1) ? "yes" : "no: " $2 }')" "yes"
# Key updates started by the client: two, so the key phase is back at 0;
# the 2 MB file needs many packets after each.
check "key updates" "$(client --rounds 3 --key-update /big.txt | cut -d' ' -f1,2 | tr '\n' ' ')" "200 2000000 200 2000000 key-phase 1 200 2000000 key-phase 0 "
# Connection migration: the client moves to a new port and connection id
# twice, closing the old socket, and the replies follow it.
check "connection migration" "$(client --rounds 3 --migrate /hello /big.txt | cut -d' ' -f1,2 | tr '\n' ' ')" "200 13 200 2000000 200 13 200 2000000 moved 200 13 200 2000000 moved "
# Retry: the handshake starts again with the token, and the request works.
check "Retry" "$(client_on "$retry_port" --stats / | grep -v '^qpack\|^largest' | tr '\n' ' ')" "200 13 after a retry retries 1 "
# 0-RTT: the first connection gets a ticket that allows early data; the
# next sends its requests in 0-RTT and they are answered, a proxied one
# with Early-Data: 1, and a backend's 425 is asked again after the
# handshake. The same ticket again is a replay: no early data, the requests
# go after the handshake.
check "0-RTT" "$(client_on "$early_port" --zero-rtt 2 /hello /early-data /too-early | tr '\n' ' ')" \
    "ticket early-data True 200 11 hello early 200 1 1 200 5 later early accepted 200 11 hello early 200 4 none 200 5 later early rejected "
# A POST in 0-RTT waits for the handshake, so it reaches the backend
# without Early-Data.
check "0-RTT POST" "$(client_on "$early_port" --zero-rtt 1 --post 10 /early-data /hello | tr '\n' ' ')" \
    "ticket early-data True 200 4 none 200 11 hello early early accepted "
# Without http3_early_data, tickets allow no early data.
check "no 0-RTT by default" "$(client --zero-rtt 1 /hello | tr '\n' ' ')" \
    "ticket early-data False 200 13 hello over h3 early rejected "
# A body over the route's max_body (1 MB by default) gets 413 as soon as
# it passes the limit, before the request ends, and the client is asked to
# stop sending; a small one is read.
check "body too large" "$(client --post 3000000 --open /hello | awk '{ print $1, $NF }')" "413 stop-sending"
check "small body" "$(client --post 1000 /hello | cut -d' ' -f1)" "200"
# Stopping: a request still running is answered, the connection closes,
# and the server exits well within its grace period.
client /slow > "$work/slow.out" & cpid=$!
sleep 0.7
kill -TERM "$pid"
wait "$cpid" || true
check "answered while stopping" "$(cut -d' ' -f1,3 "$work/slow.out")" "200 slow"
for _ in $(seq 25); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
check "stopped" "$(kill -0 "$pid" 2>/dev/null && echo running || echo stopped)" "stopped"
kill "$pid" 2>/dev/null || true
pid=""
if [ "$fail" = 1 ]; then echo "--- allium stderr"; cat "$work/allium.err"; exit 1; fi
echo "h3: all passed"
