# Installing Allium

Allium is one static executable. It needs no libraries, no runtime and no
installer: copy the file onto a machine and run it. There is also a container
image that holds the same executable and nothing else.

No release has been published yet. Until one is, build the binaries and the
image from source as described below; the steps are the ones a release uses.

## The binaries

| Platform | File | Notes |
|---|---|---|
| Linux, x86-64 | `allium-VERSION-x86_64-linux` | static ELF: no C library or other files needed, so it runs on any distribution |
| Linux, ARM64 | `allium-VERSION-aarch64-linux` | static ELF, as above |
| macOS, Apple silicon | `allium-VERSION-aarch64-macos` | uses only the system library every macOS program uses |
| Windows, x86-64 | `allium-VERSION-x86_64-windows.exe` | uses only DLLs that ship with Windows |

Each release comes with `SHA256SUMS`, the hash of every file, and
`BUILDINFO`, the Allium commit and AIL commit it was built from. Check a
download before you run it:

```sh
sha256sum -c --ignore-missing SHA256SUMS      # on macOS: shasum -a 256 -c --ignore-missing SHA256SUMS
```

Then put it on your `PATH`:

```sh
sudo install -m 0755 allium-*-x86_64-linux /usr/local/bin/allium
allium version
```

To run it as a service, see [Running as a service](cli.md#running-as-a-service).

### Building them yourself

```sh
tools/release.sh
```

That builds every platform into `dist/`, from a clean export of the current
commit (uncommitted changes are left out), and checks each result:

- **Reproducible.** Each platform is built twice, from two copies of the
  source at different paths, and the two files must be identical byte for
  byte. Anyone with the same commit gets the same files, so the hashes in a
  release's `SHA256SUMS` can be checked by rebuilding.
- **Static.** A Linux binary must have no program interpreter and no dynamic
  section.
- **Working.** Every binary this machine can run prints its version and
  checks a configuration. On Linux x86-64, the ARM64 binary runs through
  `qemu-aarch64` when it is installed. The macOS and Windows binaries are
  built and hashed here, and run on their own systems.

`tools/release.sh x86_64-linux aarch64-linux` builds only the platforms
named, `--once` skips the second build, and `--out DIR` writes somewhere
other than `dist/`. AIL builds for every platform from any of them, so one
machine makes the whole set.

## The container image

The image is built `FROM scratch`: the static Linux binary, the Mozilla CA
roots (for backends over HTTPS, ACME and the other TLS clients), and a
starter configuration. It has no shell, no package manager and no libc, and
it runs as the unprivileged user `allium` (uid and gid 65532). It is built for
`linux/amd64` and `linux/arm64`.

```sh
docker run --rm -p 8080:8080 allium:VERSION
```

That serves a starter page on port 8080. To serve your own site, mount your
configuration and your files:

```sh
docker run -d --name allium \
    -p 80:80 -p 443:443 -p 443:443/udp \
    -v "$PWD/allium.conf:/etc/allium/allium.conf:ro" \
    -v "$PWD/site:/srv/www:ro" \
    -v allium-data:/var/lib/allium \
    allium:VERSION
```

| Path | What it holds |
|---|---|
| `/usr/bin/allium` | the binary, also the entry point: `docker run IMAGE check` runs `allium check` |
| `/etc/allium/allium.conf` | the configuration `run` serves; the starter one serves `/srv/www` on port 8080 |
| `/srv/www` | the starter site |
| `/var/lib/allium` | a volume for certificates, ACME accounts and the local CA (`storage`, see [automatic-https.md](automatic-https.md#the-storage-directory)); keep it, or every restart asks the CA for new certificates |
| `/etc/ssl/certs/ca-certificates.crt` | the CA roots, named by `SSL_CERT_FILE` |

The container stops gracefully on `SIGTERM` (`docker stop`), finishing the
requests in flight, and `docker kill -s HUP allium` reloads the
configuration, as `allium reload` does.

**Ports.** The process is not root, yet it can listen on ports 80 and 443:
Docker lets any process in a container bind ports below 1024 (it sets
`net.ipv4.ip_unprivileged_port_start` to 0), so automatic HTTPS works as it
does outside a container. Kubernetes and some Podman setups leave that at
1024; there, either set that sysctl for the pod, or listen on ports such as
8080 and 8443 in `allium.conf` and map them. The `user` setting is not
needed in the image.

### Building it yourself

```sh
tools/docker.sh
```

That builds the two Linux binaries with `tools/release.sh`, then the image for
each architecture, and tests it. It needs Docker with Buildx.

- It writes `dist/allium-image-amd64.tar` and `dist/allium-image-arm64.tar`
  (OCI archives, which `docker load`, Podman and registries accept) and loads
  this machine's architecture as `allium:VERSION`.
- **Reproducible.** Every timestamp in the image is the commit's time, the
  Alpine image the CA roots come from is pinned by digest, and nothing is
  downloaded during the build. Each architecture is built twice without the
  build cache, and the two must have the same digest.
- **Tested.** The loaded image must run as 65532, print its version, check
  its starter configuration and serve the starter page.

`tools/docker.sh --no-release` uses the binaries already in `dist/`.

To update the CA roots, change the digest of the `alpine` image in the
`Dockerfile` to a newer one.

## Publishing

Publishing a binary or an image is a separate, manual step that needs the
designer's approval each time (see the [v1 specification](v1-spec.md), section
3.10). The scripts above build and test; they never publish.
