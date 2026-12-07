#!/usr/bin/env bash
# Fuzzes every parser (v1 spec, section 3.10): each property in fuzz.ail runs as a coverage-guided
# fuzzer, keeping its corpus in .fuzz-corpus/NAME/ so the next run starts where this one stopped.
# Each run starts from the seeds in tests/fuzz-seeds/NAME/ (tools/fuzz-seeds.py writes them). A crash is
# written to .fuzz-corpus/NAME/crash-HASH and replayed first next time.
#
#   tools/fuzz.sh                     30 seconds per property, one property per core
#   tools/fuzz.sh 600                 10 minutes per property
#   tools/fuzz.sh 600 fuzz_http1      only the properties whose names contain one of the words
#
# FUZZ_JOBS=N runs N properties at once (default: the number of cores). Each run's output is in
# .fuzz-corpus/NAME.log. A run that outlives its time by more than five minutes is stopped and
# reported as a hang. The summary lists every property, and the exit status is 1 if any failed.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
secs="${1:-30}"
shift || true
ail="$(tools/ail.sh --path)"
jobs="${FUZZ_JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)}"

names=()
for name in $(grep -o '^@test fn fuzz_[a-z0-9_]*' fuzz.ail | sed 's/@test fn //'); do
    if [ "$#" -eq 0 ]; then names+=("$name"); continue; fi
    for want in "$@"; do
        case "$name" in *"$want"*) names+=("$name"); break ;; esac
    done
done
[ "${#names[@]}" -gt 0 ] || { echo "fuzz.sh: no property matches $*" >&2; exit 2; }

mkdir -p .fuzz-corpus
one() {
    local name="$1" log=".fuzz-corpus/$1.log" status=0
    mkdir -p ".fuzz-corpus/$name"
    if [ -d "tests/fuzz-seeds/$name" ]; then cp tests/fuzz-seeds/"$name"/* ".fuzz-corpus/$name/"; fi
    timeout "$((secs + 300))" "$ail" test --fuzz "$name" --time "$((secs * 1000))" \
        --corpus ".fuzz-corpus/$name" fuzz.ail > "$log" 2>&1 || status=$?
    case "$status" in
        0) echo "ok    $name: $(grep -o '[0-9]* runs, [0-9]* kept' "$log" | head -n 1)" ;;
        124) echo "HANG  $name (see $log)" ;;
        *) echo "FAIL  $name (see $log)" ;;
    esac
}
export -f one
export ail secs

printf '%s\n' "${names[@]}" | xargs -P "$jobs" -I{} bash -c 'one {}' | tee .fuzz-corpus/summary.txt
! grep -q '^\(FAIL\|HANG\)' .fuzz-corpus/summary.txt
