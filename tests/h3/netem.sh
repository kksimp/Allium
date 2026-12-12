#!/usr/bin/env bash
# HTTP/3 downloads over a simulated network: Linux `tc netem` on the
# loopback device adds delay, loss or a narrow link with a short queue, and
# aioquic (as in tests/h3/run.sh) downloads a 20 MB file from Allium three
# times per profile. Prints the time and throughput of each profile.
#
#   tests/h3/netem.sh                 this tree
#   tests/h3/netem.sh --compare REF   this tree, then the commit REF (for
#                                     example origin/main), built the same way
#
# This tree runs each profile twice: with the default congestion control
# (`tree`) and with `http3_congestion bbr` (`bbr`).
#
# Needs root (or sudo), `tc` with the netem and tbf qdiscs, python3 with
# venv, network access to PyPI and openssl. It changes the loopback
# device's queueing for the length of the run and puts it back on exit; run
# it on a test machine, not one serving anything over loopback.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(pwd)
compare=""
[ "${1:-}" = --compare ] && compare="${2:?--compare needs a commit}"
sudo=""; [ "$(id -u)" = 0 ] || sudo=sudo
command -v tc >/dev/null || { echo "netem.sh: needs tc (iproute2)" >&2; exit 2; }
work=$(mktemp -d)
pid=""
cleanup() {
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
    $sudo tc qdisc del dev lo root 2>/dev/null || true
    [ -d "$work/ref" ] && git -C "$root" worktree remove --force "$work/ref" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
python3 -m venv "$work/venv" > /dev/null
"$work/venv/bin/pip" install -q aioquic==1.9.2 > /dev/null
ail=$(tools/ail.sh --path)
"$ail" build . -o "$work/allium-tree" > /dev/null
if [ -n "$compare" ]; then
    git worktree add -q --detach "$work/ref" "$compare"
    (cd "$work/ref" && "$ail" build . -o "$work/allium-ref" > /dev/null)
fi
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$work/key.pem" \
    -out "$work/cert.pem" -days 2 -subj /CN=localhost -addext subjectAltName=DNS:localhost 2>/dev/null
mkdir -p "$work/www"
head -c 20000000 /dev/zero | tr '\0' 'b' > "$work/www/big.txt"
port=$(( 20000 + RANDOM % 20000 ))
printf 'localhost:%s\n    tls %s/cert.pem %s/key.pem\n    http3 on\n    root %s/www\n    files\n' \
    "$port" "$work" "$work" "$work" > "$work/allium.conf"
sed 's/^    http3 on$/    http3 on\n    http3_congestion bbr/' "$work/allium.conf" > "$work/bbr.conf"

# Each profile: a name, then the tc commands that set it up on lo (the
# delay applies each way, so 25ms is a 50 ms round trip).
profiles=(
    "none|"
    "rtt-50ms|tc qdisc add dev lo root netem delay 25ms limit 100000"
    "rtt-50ms-loss-1%|tc qdisc add dev lo root netem delay 25ms loss 1% limit 100000"
    "rtt-50ms-50mbit-short-queue|tc qdisc add dev lo root handle 1: netem delay 25ms limit 100000; tc qdisc add dev lo parent 1: handle 2: tbf rate 50mbit burst 32kbit limit 30000"
)

run_one() { # binary, profile, label, config
    local bin=$1 name=${2%%|*} setup=${2#*|} t0 t1 got total=0 ok=0
    "$bin" run "$work/$4" 2> "$work/allium.err" & pid=$!
    sleep 1
    $sudo tc qdisc del dev lo root 2>/dev/null || true
    if [ -n "$setup" ]; then
        IFS=';' read -ra cmds <<< "$setup"
        for c in "${cmds[@]}"; do $sudo $c; done
    fi
    for _ in 1 2 3; do
        t0=$(date +%s.%N)
        got=$(timeout 300 "$work/venv/bin/python" -I tests/h3/client.py "$port" "$work/cert.pem" --wait 280 /big.txt 2>&1 | cut -d' ' -f1,2 || true)
        t1=$(date +%s.%N)
        if [ "$got" = "200 20000000" ]; then
            ok=$((ok + 1)); total=$(awk "BEGIN{print $total + $t1 - $t0}")
        fi
    done
    $sudo tc qdisc del dev lo root 2>/dev/null || true
    kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=""
    if [ "$ok" = 0 ]; then
        printf '%-30s %-6s failed (%s)\n' "$name" "$3" "$got"
    else
        printf '%-30s %-6s %d/3 ok  %6.2f s each  %7.1f Mbit/s\n' "$name" "$3" "$ok" \
            "$(awk "BEGIN{print $total / $ok}")" "$(awk "BEGIN{print 160 * $ok / $total}")"
    fi
}

for p in "${profiles[@]}"; do
    run_one "$work/allium-tree" "$p" tree allium.conf
    run_one "$work/allium-tree" "$p" bbr bbr.conf
    if [ -n "$compare" ]; then run_one "$work/allium-ref" "$p" ref allium.conf; fi
done
