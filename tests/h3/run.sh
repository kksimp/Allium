#!/usr/bin/env bash
# HTTP/3 against a real client: aioquic (BSD-3-Clause, a test tool only) in
# a throwaway virtual environment asks a running Allium for a small reply,
# a static file of 2 MB, several requests at once on one connection, and
# requests whose headers use the QPACK dynamic table.
# Needs python3 with venv and network access to PyPI. Run from the
# repository root: tests/h3/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
pid=""
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT
python3 -m venv "$work/venv" > /dev/null
"$work/venv/bin/pip" install -q aioquic==1.9.2 > /dev/null
ail=$(tools/ail.sh --path)
"$ail" build . -o "$work/allium" > /dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$work/key.pem" \
    -out "$work/cert.pem" -days 2 -subj /CN=localhost -addext subjectAltName=DNS:localhost 2>/dev/null
mkdir -p "$work/www"
head -c 2000000 /dev/zero | tr '\0' 'b' > "$work/www/big.txt"
port=$(( 20000 + RANDOM % 20000 ))
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    /hello\n        respond 200 "hello over h3"\n    root %s/www\n    files\n' \
    "$port" "$work" "$work" "$work" > "$work/allium.conf"
"$work/allium" run "$work/allium.conf" 2> "$work/allium.err" & pid=$!
sleep 1
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fail=1; fi; }
client() { timeout 60 "$work/venv/bin/python" -I tests/h3/client.py "$port" "$work/cert.pem" "$@" 2>&1 || true; }
check "small reply" "$(client /hello)" "200 13 hello over h3"
check "2 MB file" "$(client /big.txt | cut -d' ' -f1,2)" "200 2000000"
check "four at once" "$(client /hello /hello /big.txt /missing | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 404 "
# The second round's field sections refer to entries the first round put in
# Allium's QPACK dynamic table.
qp=$(client --rounds 2 --stats /hello /hello)
check "QPACK dynamic table" "$(echo "$qp" | head -4 | cut -d' ' -f1 | tr '\n' ' ')" "200 200 200 200 "
check "QPACK encoder stream used" "$(echo "$qp" | awk '/^qpack-encoder-bytes/ { print ($2 > 1) ? "yes" : "no: " $2 }')" "yes"
if [ "$fail" = 1 ]; then echo "--- allium stderr"; cat "$work/allium.err"; exit 1; fi
echo "h3: all passed"
