#!/usr/bin/env bash
# Fuzzes every parser in the config module (spec 3.10): each property in fuzz.ail runs as a
# coverage-guided fuzzer, keeping its corpus in .fuzz-corpus/ so the next run starts where this
# one stopped. A crash is written to .fuzz-corpus/NAME/crash-HASH and replayed first next time.
#
#   tools/fuzz.sh            30 seconds per property
#   tools/fuzz.sh 600        10 minutes per property
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
secs="${1:-30}"
ail="$(tools/ail.sh --path)"
fail=0
for name in $(grep -o '^@test fn fuzz_[a-z_]*' fuzz.ail | sed 's/@test fn //'); do
    "$ail" test --fuzz "$name" --time "$((secs * 1000))" --corpus ".fuzz-corpus/$name" fuzz.ail || fail=1
done
exit "$fail"
