#!/usr/bin/env bash
# Puts the AIL toolchain that Allium pins (.ail-version) in ~/.cache/allium/ail and prints the path of its `ail` command.
# It lives outside the repository because `ail test` copies the package directory.
#
#   tools/ail.sh            set up (first run clones and builds; later runs only check the pin)
#   tools/ail.sh --path     print the path of `ail` only
#
# AIL_SRC=DIR uses an existing kksimp/ail checkout instead of that clone (it is moved to the pinned commit).
#
# AIL builds itself from a published seed (AIL ADR 0855). Some hosts can't reach the seed mirror; for those this
# script falls back to the oldest seed on GitHub releases and rebuilds the compiler at each later seed's commit
# until it reaches the pin (the "seed chain", about a minute per step).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pin="$(head -n 1 "$root/.ail-version")"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/allium"
src="${AIL_SRC:-$cache/ail}"
quiet=; [ "${1:-}" = --path ] && quiet=1
say() { [ -n "$quiet" ] || echo "ail.sh: $*" >&2; }

if [ ! -e "$src/.git" ]; then
    say "cloning kksimp/ail into $src"
    mkdir -p "$(dirname "$src")"
    git clone -q https://github.com/kksimp/ail "$src"
fi
if [ "$(git -C "$src" rev-parse HEAD)" != "$pin" ]; then
    git -C "$src" cat-file -e "$pin^{commit}" 2>/dev/null || git -C "$src" fetch -q origin
    git -C "$src" -c advice.detachedHead=false checkout -q --detach "$pin"
    say "AIL at $pin"
fi

# The seed chain: the GitHub seed, then the commit each later seed was cut from. Only used when fetch-seed fails.
CHAIN_SEED=seed-2026.11.21a
CHAIN_COMMITS="b0f34391 94c2607b f084d30a cdb9660a 5eff19eb c4a731875^ 555977a9 eae20bf9 266f882b 04f4f2a2 96bce25a bb65a7ec 41f4c4f0 418e40c5 65f678f7 f7a785d4 d2a59896 3c0ffe21 ec9e770c dd69fd06 a5178c49"

seed_chain() {
    local want_tag work prev n c wt out asset id
    want_tag="$(head -n 1 "$src/tools/release/SEED_TAG")"
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) asset=ail-seed-x86_64-linux ;;
        Linux-aarch64 | Linux-arm64) asset=ail-seed-aarch64-linux ;;
        Darwin-arm64) asset=ail-seed-aarch64-macos ;;
        *) echo "ail.sh: no seed for $(uname -s) $(uname -m)" >&2; exit 2 ;;
    esac
    work="$cache/seed-chain"
    rm -rf "$work"; mkdir -p "$work"
    say "seed mirror unreachable: rebuilding through the seed chain from $CHAIN_SEED"
    if command -v gh >/dev/null 2>&1; then
        id="$(gh api "repos/kksimp/ail/releases/tags/$CHAIN_SEED" --jq ".assets[] | select(.name == \"$asset\") | .id")"
        gh api -H "Accept: application/octet-stream" "repos/kksimp/ail/releases/assets/$id" > "$work/seed"
    else
        curl -fsSL -o "$work/seed" "https://github.com/kksimp/ail/releases/download/$CHAIN_SEED/$asset"
    fi
    chmod +x "$work/seed"
    git -C "$src" rev-parse --is-shallow-repository | grep -q true && git -C "$src" fetch -q --unshallow origin
    prev="$work/seed"; n=0
    for c in $CHAIN_COMMITS; do
        n=$((n + 1)); wt="$work/wt$n"; out="$work/c$n"
        git -C "$src" worktree add -f --detach "$wt" "$c" >/dev/null 2>&1
        say "chain step $n of $(echo $CHAIN_COMMITS | wc -w): $c"
        AIL_ROOT="$wt" "$prev" build "$wt/compiler/main.ail" -o "$out" > "$work/log$n" 2>&1 || {
            tail -5 "$work/log$n" >&2; echo "ail.sh: seed chain failed at $c" >&2; exit 1; }
        git -C "$src" worktree remove --force "$wt"
        prev="$out"
    done
    mkdir -p "$src/.native"
    cp "$prev" "$src/.native/seed"
    echo "$want_tag" > "$src/.native/seed.tag"
    rm -rf "$work"
}

want_tag="$(head -n 1 "$src/tools/release/SEED_TAG")"
if [ "$(cat "$src/.native/seed.tag" 2>/dev/null || true)" != "$want_tag" ] || [ ! -x "$src/.native/seed" ]; then
    mkdir -p "$src/.native"
    if "$src/tools/release/fetch-seed.sh" >/dev/null 2>&1; then
        echo "$want_tag" > "$src/.native/seed.tag"
        say "fetched $want_tag"
    else
        seed_chain
    fi
fi
# The first command builds the native CLI (stage 1 and stage 2) from the seed.
"$src/ail" help >/dev/null
echo "$src/ail"
