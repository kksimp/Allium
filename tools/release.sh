#!/usr/bin/env bash
# Builds Allium's release binaries: one static executable per platform, each built twice from a clean export of the
# commit to prove the build is reproducible. From the repository root:
#
#   tools/release.sh                      every platform, into dist/
#   tools/release.sh x86_64-linux ...     only the platforms named
#   tools/release.sh --once               build each platform once (no reproducibility check)
#   tools/release.sh --out DIR            write to DIR instead of dist/
#
# It writes dist/allium-VERSION-PLATFORM (`.exe` on Windows), dist/SHA256SUMS and dist/BUILDINFO (the Allium
# commit, the AIL commit, the compiler's own hash), then checks each binary: Linux ones have no program interpreter
# and no dynamic section, and every binary that this host can run (natively, or through qemu-user for the other
# Linux architecture) prints its version and checks a configuration. It publishes nothing.
#
# Only committed files go into a release: the source is `git archive HEAD`, so a dirty tree builds what is
# committed (and says so). Exit codes: 0 every platform built, reproduced and passed its checks; 1 a failure.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

ALL_TARGETS="x86_64-linux aarch64-linux aarch64-macos x86_64-windows"
targets=""; out="$root/dist"; twice=1
while [ $# -gt 0 ]; do
    case "$1" in
        --once) twice= ;;
        --out) out="$(mkdir -p "$2" && cd "$2" && pwd)"; shift ;;
        -h | --help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) echo "release.sh: unknown option $1" >&2; exit 1 ;;
        *)
            case " $ALL_TARGETS aarch64-windows " in
                *" $1 "*) targets="$targets $1" ;;
                *) echo "release.sh: unknown platform $1 (one of: $ALL_TARGETS aarch64-windows)" >&2; exit 1 ;;
            esac ;;
    esac
    shift
done
targets="${targets:-$ALL_TARGETS}"

fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
step() { echo "== $*" >&2; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

ail="$(tools/ail.sh --path)"
commit="$(git rev-parse HEAD)"
version="$(sed -n 's/^pub VERSION := "\(.*\)"$/\1/p' version/version.ail)"
ail_commit="$(head -n 1 .ail-version)"
[ -n "$version" ] || { echo "release.sh: no VERSION in version/version.ail" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || echo "release.sh: the working tree has changes; building the commit $commit without them" >&2

# Two exports of the commit at different paths, so a build that depended on its directory would show up as a
# difference between them.
work="$(mktemp -d "${TMPDIR:-/tmp}/allium-release.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export_src() { mkdir -p "$1"; git archive --format=tar HEAD | tar -x -C "$1"; }
export_src "$work/a/allium"
[ -z "$twice" ] || export_src "$work/second-build/src/allium"

mkdir -p "$out"
rm -f "$out"/allium-* "$out/SHA256SUMS" "$out/BUILDINFO"

name_for() { case "$1" in *-windows) echo "allium-$version-$1.exe" ;; *) echo "allium-$version-$1" ;; esac; }

for t in $targets; do
    name="$(name_for "$t")"
    step "build $t"
    if ! (cd "$work/a/allium" && "$ail" build . --target "$t" --no-cache -o "$out/$name") > "$work/$t.log" 2>&1; then
        tail -20 "$work/$t.log" >&2; bad "ail build --target $t"; continue
    fi
    if [ -n "$twice" ]; then
        if ! (cd "$work/second-build/src/allium" && "$ail" build . --target "$t" --no-cache -o "$work/$name") > "$work/$t.2.log" 2>&1; then
            tail -20 "$work/$t.2.log" >&2; bad "second ail build --target $t"; continue
        fi
        if [ "$(sha "$out/$name")" != "$(sha "$work/$name")" ]; then
            bad "$t is not reproducible: two builds of $commit differ ($out/$name and the second build)"
            cp "$work/$name" "$out/$name.second-build"
        fi
    fi
done

# Static: a Linux binary has no program interpreter (PT_INTERP) and no dynamic section (PT_DYNAMIC), so it runs
# on any Linux kernel with nothing else installed.
if command -v readelf >/dev/null 2>&1; then
    for t in $targets; do
        case "$t" in *-linux) ;; *) continue ;; esac
        f="$out/$(name_for "$t")"; [ -f "$f" ] || continue
        step "static $t"
        if readelf -lW "$f" 2>/dev/null | grep -Eq '^ *(INTERP|DYNAMIC) '; then bad "$t is dynamically linked"; fi
    done
else
    echo "skipped: the static check needs readelf" >&2
fi

# Smoke test: every binary this host can run prints its version and checks a configuration.
host="$(uname -s)-$(uname -m)"
first_of() { for c in "$@"; do if command -v "$c" >/dev/null 2>&1; then echo "$c"; return; fi; done; echo none; }
runner_for() {
    case "$host:$1" in
        Linux-x86_64:x86_64-linux | Linux-aarch64:aarch64-linux | Darwin-arm64:aarch64-macos) echo "" ;;
        Linux-x86_64:aarch64-linux) first_of qemu-aarch64-static qemu-aarch64 ;;
        Linux-aarch64:x86_64-linux) first_of qemu-x86_64-static qemu-x86_64 ;;
        *) echo none ;;
    esac
}
printf ':8080\n    files .\n' > "$work/smoke.conf"
for t in $targets; do
    f="$out/$(name_for "$t")"; [ -f "$f" ] || continue
    runner="$(runner_for "$t")"
    if [ "$runner" = none ]; then echo "skipped: $t can't run on this host" >&2; continue; fi
    step "smoke $t${runner:+ (through $runner)}"
    got="$($runner "$f" version 2>&1)" || bad "$t: allium version failed: $got"
    case "$got" in "allium $version (AIL ${ail_commit:0:10})") ;; *) bad "$t: allium version printed: $got" ;; esac
    $runner "$f" check -q "$work/smoke.conf" >/dev/null 2>&1 || bad "$t: allium check failed on a minimal configuration"
done

step "checksums"
(cd "$out" && for f in allium-*; do case "$f" in *.second-build) continue ;; esac; echo "$(sha "$f")  $f"; done) > "$out/SHA256SUMS"
{
    echo "allium_version $version"
    echo "allium_commit $commit"
    echo "ail_commit $ail_commit"
    echo "ail_compiler_sha256 $(sha "$(dirname "$ail")/.native/ail" 2>/dev/null || echo unknown)"
    echo "built_on $host"
    echo "reproducibility_checked $([ -n "$twice" ] && echo yes || echo no)"
} > "$out/BUILDINFO"
cat "$out/SHA256SUMS" >&2

if [ "$fail" = 0 ]; then echo "release.sh: all passed ($out)" >&2; else echo "release.sh: FAILED" >&2; exit 1; fi
