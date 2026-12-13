# h2load with HTTP/3 (row 8). Distribution packages build h2load without QUIC, so this builds it from the
# release tarballs that bench/run.sh downloads into the build context (versions in bench/versions.env):
# OpenSSL (its QUIC API), nghttp3, ngtcp2, then nghttp2's h2load.
FROM ubuntu:24.04 AS build
RUN apt-get update -q && apt-get install -y -q --no-install-recommends \
        build-essential perl pkg-config libev-dev libc-ares-dev zlib1g-dev xz-utils \
    && rm -rf /var/lib/apt/lists/*
COPY src /src
ENV P=/opt/h2load PKG_CONFIG_PATH=/opt/h2load/lib/pkgconfig LDFLAGS="-Wl,-rpath,/opt/h2load/lib"
RUN cd /src && for f in *.tar.*; do tar xf "$f"; done \
    && cd /src/openssl-* && ./config --prefix=$P --libdir=lib no-docs no-tests >/dev/null \
        && make -j"$(nproc)" >/dev/null && make install_sw >/dev/null \
    && cd /src/nghttp3-* && ./configure -q --prefix=$P --enable-lib-only && make -j"$(nproc)" >/dev/null && make install >/dev/null \
    && cd /src/ngtcp2-* && ./configure -q --prefix=$P --enable-lib-only --with-openssl \
        && make -j"$(nproc)" >/dev/null && make install >/dev/null \
    && cd /src/nghttp2-* && ./configure -q --prefix=$P --enable-app --enable-http3 \
        && make -j"$(nproc)" >/dev/null && make install >/dev/null \
    && rm -rf $P/share $P/include $P/lib/*.a $P/bin/nghttp $P/bin/nghttpd $P/bin/nghttpx

FROM ubuntu:24.04
RUN apt-get update -q && apt-get install -y -q --no-install-recommends libev4 libc-ares2 zlib1g \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /opt/h2load /opt/h2load
ENTRYPOINT ["/opt/h2load/bin/h2load"]
