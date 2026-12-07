#!/usr/bin/env bash
# Allium's test suite, from the repository root:
#
#   tools/test.sh            everything below; prints failures and one summary line
#   tools/test.sh cli        only the command-line tests
#   tools/test.sh e2e        only the end-to-end tests (tests/e2e/run.sh and tests/e2e/ai.sh)
#
# 1. The AIL pin in .ail-version matches version/version.ail.
# 2. `ail fmt --check` and `ail check` over the package and the standalone programs (tools/clitest, bench/report).
# 3. `ail test` runs every @test in them.
# 4. `ail build` writes .build/allium, and tools/clitest runs tests/cli/*.test against it.
# 5. `bash -n` on every shell script.
# 6. tests/e2e/run.sh: real requests with curl against a running server (skipped without curl and openssl), and
#    tests/e2e/ai.sh: the AI features against a mock model server.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
only="${1:-}"
ail="$(tools/ail.sh --path)"
fail=0
step() { echo "== $*" >&2; }
bad() { echo "FAIL: $*" >&2; fail=1; }

# The standalone AIL programs beside the package (each checked and tested on its own).
PROGRAMS="tools/clitest/clitest.ail bench/report/report.ail bench/aiload/aiload.ail tests/e2e/backend.ail tests/e2e/wsclient.ail tests/e2e/h2ws.ail tests/e2e/model.ail tests/e2e/fcgi.ail tests/e2e/grpc.ail"

ail_files() { git ls-files '*.ail'; git ls-files --others --exclude-standard '*.ail'; }

if [ -z "$only" ]; then
    step "pin"
    pin="$(head -n 1 .ail-version)"
    grep -q "AIL_COMMIT := \"$pin\"" version/version.ail || bad "version/version.ail's AIL_COMMIT is not .ail-version ($pin)"

    step "fmt"
    for f in $(ail_files); do
        "$ail" fmt --check "$f" >/dev/null 2>&1 || bad "not formatted: $f (run: $ail fmt $f)"
    done

    step "check"
    "$ail" check --no-tests . || bad "ail check ."
    for p in $PROGRAMS; do "$ail" check --no-tests "$p" || bad "ail check $p"; done

    step "unit tests"
    "$ail" test . || bad "ail test ."
    for p in $PROGRAMS; do "$ail" test "$p" || bad "ail test $p"; done

    step "shell"
    for f in $(git ls-files '*.sh'); do bash -n "$f" || bad "bash -n $f"; done
fi

if [ "$only" = e2e ]; then
    tests/e2e/run.sh || exit 1
    tests/e2e/ai.sh || exit 1
    exit 0
fi

step "build"
mkdir -p .build
"$ail" build . -o .build/allium || { bad "ail build"; exit 1; }

step "cli tests"
"$ail" run tools/clitest/clitest.ail "$root/.build/allium" tests/cli || bad "cli tests"

if [ -z "$only" ]; then
    step "e2e"
    if command -v curl >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1; then
        tests/e2e/run.sh || bad "e2e"
        tests/e2e/ai.sh || bad "ai e2e"
    else
        echo "skipped: tests/e2e/run.sh needs curl and openssl" >&2
    fi
fi

if [ "$fail" = 0 ]; then echo "tools/test.sh: all passed" >&2; else echo "tools/test.sh: FAILED" >&2; exit 1; fi
