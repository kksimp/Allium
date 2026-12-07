#!/usr/bin/env bash
# The v1 acceptance suite (docs/v1-spec.md section 8): the five reference nginx configurations in this
# directory, each served by nginx, converted with `allium import` and served by Allium, and as written by hand
# in examples/ and served by Allium, all against the same requests. Run from the repository root:
#
#   tests/nginx/run.sh                 nginx, allium and example, all five configurations
#   tests/nginx/run.sh allium 2 4      the imported configurations 2 and 4 only
#   NGINX=/opt/nginx/sbin/nginx tests/nginx/run.sh nginx
#
# Needs python3, openssl, nginx 1.25.1 or later built with the stream and ssl modules (NGINX names it when it
# is not the nginx on PATH), and php-fpm for configuration 4. Example 1 uses automatic HTTPS on ports 80 and 443,
# so it runs only as root. The suite itself is tests/nginx/acceptance.py.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
which="${1:-all}"
case "$which" in
    nginx | allium | example | all) shift || true ;;
    *) which=all ;;
esac
servers="$which"
[ "$which" = all ] && servers="nginx allium example"
built=
fail=0
for s in $servers; do
    args=(--server "$s")
    if [ "$s" != nginx ]; then
        if [ -z "$built" ]; then
            ail="$(tools/ail.sh --path)"
            mkdir -p .build
            "$ail" build . -o .build/allium || { echo "acceptance: allium does not build"; exit 1; }
            built=1
        fi
        args+=(--allium "$root/.build/allium")
    fi
    [ -n "${NGINX:-}" ] && args+=(--nginx "$NGINX")
    python3 tests/nginx/acceptance.py "${args[@]}" "$@" || fail=1
done
exit $fail
