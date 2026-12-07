#!/usr/bin/env bash
# Builds Allium's container image from the Dockerfile, for linux/amd64 and linux/arm64, and tests it. From the
# repository root:
#
#   tools/docker.sh                  build the Linux binaries (tools/release.sh), then both images, then test
#   tools/docker.sh --no-release     use the binaries already in dist/
#
# It writes dist/allium-image-ARCH.tar (an OCI archive per architecture) and loads the image for this host's
# architecture as `allium:VERSION`. Each image is built twice without the build cache and must come out with the
# same digest, because every timestamp in it is the commit's time (SOURCE_DATE_EPOCH). The test then runs the
# loaded image: it starts as user 65532, prints its version, and serves the starter page on port 8080.
# It publishes nothing: pushing an image needs the designer's approval each time (spec 3.10).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

release=1
for a in "$@"; do
    case "$a" in
        --no-release) release= ;;
        -h | --help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "docker.sh: unknown option $a" >&2; exit 1 ;;
    esac
done

fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
step() { echo "== $*" >&2; }

command -v docker >/dev/null 2>&1 || { echo "docker.sh: needs docker with buildx" >&2; exit 1; }
version="$(sed -n 's/^pub VERSION := "\(.*\)"$/\1/p' version/version.ail)"
tag="allium:$version"
if [ -n "$release" ]; then tools/release.sh x86_64-linux aarch64-linux || exit 1; fi
for arch in x86_64 aarch64; do
    [ -f "dist/allium-$version-$arch-linux" ] || { echo "docker.sh: dist/allium-$version-$arch-linux is missing (run tools/release.sh)" >&2; exit 1; }
done

# The OCI exporter needs Docker's containerd image store (the default since Docker 29) or a BuildKit container
# builder: with the older store, run `docker buildx create --use --driver docker-container` once, or name a builder
# in BUILDX_BUILDER.
export SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"

build() { # build PLATFORM DEST
    docker buildx build --no-cache --platform "$1" \
        --build-arg SOURCE_DATE_EPOCH \
        --output "type=oci,dest=$2,rewrite-timestamp=true" . >/dev/null 2>"$2.log" || { tail -20 "$2.log" >&2; return 1; }
    rm -f "$2.log"
}
digest() { tar -xOf "$1" index.json | sed -n 's/.*"digest":"\(sha256:[0-9a-f]*\)".*/\1/p' | head -n 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/allium-docker.XXXXXX")"
trap 'rm -rf "$work"' EXIT
for arch in amd64 arm64; do
    step "image linux/$arch"
    tar_out="dist/allium-image-$arch.tar"
    build "linux/$arch" "$tar_out" || { bad "docker build linux/$arch"; continue; }
    build "linux/$arch" "$work/again.tar" || { bad "second docker build linux/$arch"; continue; }
    d1="$(digest "$tar_out")"; d2="$(digest "$work/again.tar")"
    if [ -z "$d1" ] || [ "$d1" != "$d2" ]; then bad "linux/$arch image is not reproducible ($d1 then $d2)"; fi
    echo "linux/$arch $d1" >&2
done

case "$(uname -m)" in x86_64 | amd64) host=amd64 ;; aarch64 | arm64) host=arm64 ;; *) host= ;; esac
if [ -z "$host" ] || [ ! -f "dist/allium-image-$host.tar" ]; then
    echo "skipped: no image for this host's architecture to test" >&2
else
    step "test linux/$host"
    # Load the archive just built and checked, rather than building a third time (the docker exporter's
    # rewrite-timestamp option conflicts with unpacking into Docker's containerd image store).
    loaded="$(docker load -i "dist/allium-image-$host.tar" 2>"$work/load.log" | sed -n 's/^Loaded image\( ID\)\{0,1\}: //p' | tail -n 1)" || loaded=
    if [ -z "$loaded" ]; then tail -20 "$work/load.log" >&2; bad "docker load dist/allium-image-$host.tar"; else docker tag "$loaded" "$tag"; fi
    [ "$(docker image inspect -f '{{.Config.User}}' "$tag")" = "65532:65532" ] || bad "the image does not run as 65532:65532"
    got="$(docker run --rm "$tag" version 2>&1)" || bad "allium version in the image: $got"
    case "$got" in "allium $version "*) ;; *) bad "allium version in the image printed: $got" ;; esac
    docker run --rm --entrypoint /usr/bin/allium "$tag" check -q /etc/allium/allium.conf || bad "the starter configuration does not check"
    name="allium-test-$$"
    docker run -d --rm --name "$name" -p 127.0.0.1::8080 "$tag" >/dev/null || bad "docker run"
    port="$(docker port "$name" 8080/tcp 2>/dev/null | head -n 1 | sed 's/.*://')" || port=
    ok=
    for _ in $(seq 1 50); do
        if curl -fsS --noproxy '*' "http://127.0.0.1:$port/" 2>/dev/null | grep -q "Allium is running"; then ok=1; break; fi
        sleep 0.2
    done
    [ -n "$ok" ] || { bad "the container did not serve the starter page"; docker logs "$name" >&2 || true; }
    docker stop -t 5 "$name" >/dev/null 2>&1 || true
fi

if [ "$fail" = 0 ]; then echo "docker.sh: all passed (dist/allium-image-*.tar, $tag)" >&2; else echo "docker.sh: FAILED" >&2; exit 1; fi
