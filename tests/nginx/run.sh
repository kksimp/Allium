#!/usr/bin/env bash
# The v1 acceptance suite (docs/v1-spec.md section 8): the five reference nginx configurations in this
# directory, each served by nginx and, converted with `allium import`, by Allium, against the same requests.
# Run from the repository root:
#
#   tests/nginx/run.sh                 both servers, all five configurations
#   tests/nginx/run.sh allium 2 4      Allium only, configurations 2 and 4
#   NGINX=/opt/nginx/sbin/nginx tests/nginx/run.sh nginx
#
# Needs python3, openssl, nginx 1.25.1 or later built with the stream and ssl modules (NGINX names it when it
# is not the nginx on PATH), and php-fpm for configuration 4. The suite itself is tests/nginx/acceptance.py.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
which="${1:-both}"
case "$which" in
    nginx | allium | both) shift || true ;;
    *) which=both ;;
esac
servers="$which"
[ "$which" = both ] && servers="nginx allium"
fail=0
for s in $servers; do
    args=(--server "$s")
    if [ "$s" = allium ]; then
        ail="$(tools/ail.sh --path)"
        mkdir -p .build
        "$ail" build . -o .build/allium || { echo "acceptance: allium does not build"; exit 1; }
        args+=(--allium "$root/.build/allium")
    fi
    [ -n "${NGINX:-}" ] && args+=(--nginx "$NGINX")
    python3 tests/nginx/acceptance.py "${args[@]}" "$@" || fail=1
done
exit $fail
