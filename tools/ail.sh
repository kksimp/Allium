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
# script starts from the compiler in AIL's ready-built release instead, and rebuilds it at each later seed's commit
# if the pin needs that (the "seed chain").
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

# The seed chain: the compiler from AIL's ready-built release, then the commit each later seed was cut from, if
# the pin needs any (none so far). Only used when fetch-seed fails.
CHAIN_RELEASE=v0.3.0
CHAIN_COMMITS=""

seed_chain() {
    local want_tag work prev n c wt out name id
    want_tag="$(head -n 1 "$src/tools/release/SEED_TAG")"
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) name=ail-$CHAIN_RELEASE-linux-x64 ;;
        Linux-aarch64 | Linux-arm64) name=ail-$CHAIN_RELEASE-linux-arm64 ;;
        Darwin-arm64) name=ail-$CHAIN_RELEASE-macos-arm64 ;;
        *) echo "ail.sh: no seed for $(uname -s) $(uname -m)" >&2; exit 2 ;;
    esac
    work="$cache/seed-chain"
    rm -rf "$work"; mkdir -p "$work"
    say "seed mirror unreachable: starting from the compiler in AIL's $CHAIN_RELEASE release"
    for f in "$name.tar.gz" SHA256SUMS; do
        if command -v gh >/dev/null 2>&1; then
            id="$(gh api "repos/kksimp/ail/releases/tags/$CHAIN_RELEASE" --jq ".assets[] | select(.name == \"$f\") | .id")"
            gh api -H "Accept: application/octet-stream" "repos/kksimp/ail/releases/assets/$id" > "$work/$f"
        else
            curl -fsSL -o "$work/$f" "https://github.com/kksimp/ail/releases/download/$CHAIN_RELEASE/$f"
        fi
    done
    (cd "$work" && grep " $name.tar.gz\$" SHA256SUMS > sum &&
        if command -v sha256sum >/dev/null 2>&1; then sha256sum -c sum >/dev/null; else shasum -a 256 -c sum >/dev/null; fi) ||
        { echo "ail.sh: $name.tar.gz does not match SHA256SUMS" >&2; exit 1; }
    tar -xzf "$work/$name.tar.gz" -C "$work" "ail-$CHAIN_RELEASE/.native/ail"
    prev="$work/ail-$CHAIN_RELEASE/.native/ail"; n=0
    [ -z "$CHAIN_COMMITS" ] || ! git -C "$src" rev-parse --is-shallow-repository | grep -q true ||
        git -C "$src" fetch -q --unshallow origin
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
