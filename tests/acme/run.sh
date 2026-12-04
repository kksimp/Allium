#!/usr/bin/env bash
# Automatic HTTPS end to end: Allium gets a wildcard certificate from Pebble
# (Let's Encrypt's test CA) through DNS-01, putting the TXT record in place with
# a TSIG-signed RFC 2136 update to a small DNS server (dns_server.py, dnspython),
# and another through TLS-ALPN-01 on Pebble's TLS port (5001), then serves
# HTTPS with them. Run from the repository root:
#
#   tests/acme/run.sh
#
# Downloads Pebble (Linux x86-64 or ARM64, macOS ARM64) into ~/.cache/allium/pebble
# and dnspython into ~/.cache/allium/pydeps on first use. Nothing else leaves the
# machine. Needs curl, openssl, python3 and git. Not part of tools/test.sh.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
ail="$(tools/ail.sh --path)"
ver=v2.8.0
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) plat=linux-amd64 ;;
    Linux-aarch64 | Linux-arm64) plat=linux-arm64 ;;
    Darwin-arm64) plat=darwin-arm64 ;;
    *) echo "acme: no Pebble build for $(uname -s) $(uname -m)" >&2; exit 2 ;;
esac
cache="${XDG_CACHE_HOME:-$HOME/.cache}/allium"
peb="$cache/pebble/$ver"
mkdir -p "$peb"
if [ ! -x "$peb/pebble" ]; then
    curl -fsSL "https://github.com/letsencrypt/pebble/releases/download/$ver/pebble-$plat.tar.gz" | tar xz -C "$peb" \
        && mv "$peb/pebble-$plat/${plat%%-*}/${plat#*-}/pebble" "$peb/pebble" && chmod +x "$peb/pebble" \
        || { echo "acme: can't download Pebble" >&2; exit 2; }
fi
if [ ! -f "$peb/src/test/config/pebble-config.json" ]; then
    git clone -q --depth 1 --branch "$ver" https://github.com/letsencrypt/pebble.git "$peb/src" 2>/dev/null \
        || { echo "acme: can't fetch Pebble's test configuration" >&2; exit 2; }
fi
pydeps="$cache/pydeps"
if ! PYTHONPATH="$pydeps" python3 -c 'import dns.tsig' 2>/dev/null; then
    python3 -m pip install -q --target "$pydeps" dnspython==2.6.1 || { echo "acme: can't install dnspython" >&2; exit 2; }
fi

work="$(mktemp -d)"; pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$work"; }
trap cleanup EXIT
base=$((20000 + RANDOM % 20000))
dnsport=$base; https=$((base + 1))
secret="$(head -c 32 /dev/urandom | base64 | tr -d '\n')"

PYTHONPATH="$pydeps" python3 tests/acme/dns_server.py "$dnsport" example.test allium-key "$secret" \
    > "$work/dns.log" 2>&1 & pids+=($!)
(cd "$peb/src" && PEBBLE_VA_NOSLEEP=1 PEBBLE_WFE_NONCEREJECT=0 exec "$peb/pebble" \
    -config test/config/pebble-config.json -dnsserver "127.0.0.1:$dnsport") > "$work/pebble.log" 2>&1 & pids+=($!)
for _ in $(seq 50); do curl -fsk --noproxy '*' https://127.0.0.1:14000/dir >/dev/null 2>&1 && break; sleep 0.2; done

mkdir -p .build
"$ail" build . -o .build/allium || { echo "acme: allium does not build"; exit 1; }
cat > "$work/allium.conf" <<CONF
global
    bind 127.0.0.1
    acme_ca https://localhost:14000/dir
    storage $work/store
    email ops@example.test

*.example.test:$https, example.test:$https
    tls
        dns rfc2136 127.0.0.1:$dnsport key allium-key secret $secret
    respond 200 "hello {host}"

# TLS-ALPN-01 on Pebble's tlsPort, with a stand-in local certificate until then.
alpn.example.test:5001
    tls
        challenge tls-alpn-01
    respond 200 "alpn {host}"
CONF
# Pebble's own HTTPS certificate comes from its test CA; loopback skips any proxy.
export SSL_CERT_FILE="$peb/src/test/certs/pebble.minica.pem" NO_PROXY='*' no_proxy='*'
unset HTTPS_PROXY https_proxy HTTP_PROXY http_proxy
.build/allium run "$work/allium.conf" 2> "$work/allium.err" & apid=$!; pids+=($apid)
for _ in $(seq 300); do grep -q "serving port $https" "$work/allium.err" && break; sleep 0.2; done
for _ in $(seq 300); do grep -q "certificate for alpn.example.test obtained" "$work/allium.err" && break; sleep 0.2; done

pass=0; fail=0
expect() { # NAME ACTUAL EXPECTED
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1: got [$2], want [$3]"; fi
}
curl -fsk --noproxy '*' https://127.0.0.1:15000/roots/0 > "$work/root.pem"
curl -fsk --noproxy '*' https://127.0.0.1:15000/intermediates/0 >> "$work/root.pem"
get() { curl -s --noproxy '*' --max-time 10 --cacert "$work/root.pem" --resolve "$1:$https:127.0.0.1" "https://$1:$https/"; }
expect "wildcard name" "$(get a.example.test)" "hello a.example.test"
expect "other wildcard name" "$(get www.example.test)" "hello www.example.test"
expect "apex" "$(get example.test)" "hello example.test"
sans="$(echo | openssl s_client -connect "127.0.0.1:$https" -servername b.example.test 2>/dev/null \
    | openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -o 'DNS:[^, ]*' | paste -sd, -)"
expect "certificate names" "$sans" "DNS:*.example.test,DNS:example.test"
expect "updates signed and applied" "$(grep -c "^update _acme-challenge.example.test. \['" "$work/dns.log")" "2"
expect "record removed" "$(tail -n 1 "$work/dns.log")" "update _acme-challenge.example.test. []"
expect "tls-alpn-01" "$(curl -s --noproxy '*' --max-time 10 --cacert "$work/root.pem" --resolve "alpn.example.test:5001:127.0.0.1" https://alpn.example.test:5001/)" "alpn alpn.example.test"
expect "nothing refused" "$(grep -c refused "$work/dns.log")" "0"

# A name added by a reload gets its certificate without a restart.
cat >> "$work/allium.conf" <<CONF

alpn2.example.test:5001
    tls
        challenge tls-alpn-01
    respond 200 "added {host}"
CONF
kill -HUP "$apid"
for _ in $(seq 300); do grep -q "alpn2.example.test obtained" "$work/allium.err" && break; sleep 0.2; done
expect "name added by a reload" "$(curl -s --noproxy '*' --max-time 10 --cacert "$work/root.pem" --resolve "alpn2.example.test:5001:127.0.0.1" https://alpn2.example.test:5001/)" "added alpn2.example.test"

echo "acme: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
    echo "--- allium stderr"; cat "$work/allium.err"; echo "--- dns"; cat "$work/dns.log"; echo "--- pebble"; tail -n 20 "$work/pebble.log"
    exit 1
fi
