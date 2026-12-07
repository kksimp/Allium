# Allium's container image: the static Linux binary, the Mozilla CA roots and a starter configuration on an empty
# base. No shell, no package manager, no libc. It runs as the unprivileged user `allium` (65532).
#
# Build it with tools/docker.sh, which builds the binaries with tools/release.sh first and passes the timestamps
# that make the image reproducible. See docs/install.md.

# The roots and the file tree come from a pinned Alpine image whose base layer already carries the
# CA bundle (ca-certificates-bundle). Nothing is downloaded or installed, and the stage runs on the build host's
# own architecture, because nothing in it depends on the target's.
FROM --platform=$BUILDPLATFORM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS tree
ARG TARGETARCH
COPY dist/ /dist/
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) arch=x86_64 ;; \
        arm64) arch=aarch64 ;; \
        *) echo "no Allium binary for $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    bin="$(ls /dist/allium-*-$arch-linux)"; \
    mkdir -p /out/usr/bin /out/etc/ssl/certs /out/etc/allium /out/var/lib/allium /out/srv/www /out/tmp; \
    cp "$bin" /out/usr/bin/allium; \
    chmod 0755 /out/usr/bin/allium; \
    cp /etc/ssl/certs/ca-certificates.crt /out/etc/ssl/certs/ca-certificates.crt; \
    printf 'root:x:0:0:root:/root:/sbin/nologin\nallium:x:65532:65532:allium:/var/lib/allium:/sbin/nologin\n' > /out/etc/passwd; \
    printf 'root:x:0:\nallium:x:65532:\n' > /out/etc/group; \
    printf '# The starter configuration: serve /srv/www on port 8080.\n# Mount your own allium.conf over this file.\n:8080\n    files /srv/www\n' > /out/etc/allium/allium.conf; \
    printf '<!doctype html>\n<title>Allium</title>\n<p>Allium is running. Mount your site on /srv/www, or your own configuration on /etc/allium/allium.conf.</p>\n' > /out/srv/www/index.html; \
    chown 65532:65532 /out/var/lib/allium; \
    chmod 1777 /out/tmp

FROM scratch
COPY --from=tree /out/ /
# Certificates and other state (ACME accounts, the local CA) live in /var/lib/allium, which is $XDG_DATA_HOME/allium:
# mount a volume there to keep them across restarts. SSL_CERT_FILE is where Allium's TLS client finds the roots it trusts.
ENV XDG_DATA_HOME=/var/lib \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
VOLUME ["/var/lib/allium"]
WORKDIR /etc/allium
USER 65532:65532
EXPOSE 8080
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/allium"]
CMD ["run", "/etc/allium/allium.conf"]
