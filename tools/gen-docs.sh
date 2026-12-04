#!/usr/bin/env bash
# Regenerates the settings tables in docs/config.md from the settings table in
# config/schema.ail, through the golden file testdata/config-settings.golden.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
ail="$(tools/ail.sh --path)"
AIL_UPDATE_GOLDEN=1 "$ail" test --filter settings_reference_is_current . >/dev/null 2>&1 || true
gen=testdata/config-settings.golden
awk -v gen="$gen" '
    /^<!-- settings:start/ { print; while ((getline line < gen) > 0) print line; skip = 1; next }
    /^<!-- settings:end -->/ { skip = 0 }
    !skip { print }
' docs/config.md > docs/config.md.new
mv docs/config.md.new docs/config.md
"$ail" test --filter settings_reference_is_current . >/dev/null
echo "gen-docs.sh: docs/config.md is current" >&2
