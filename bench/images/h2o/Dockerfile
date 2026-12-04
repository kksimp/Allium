# H2O has no official image and its releases lag its main branch, which its
# authors recommend; this builds the commit in bench/versions.txt from the
# source tree that bench/run.sh puts in the build context.
FROM ubuntu:24.04 AS build
RUN apt-get update -q && apt-get install -y -q --no-install-recommends \
        build-essential cmake pkg-config libssl-dev zlib1g-dev libbrotli-dev libuv1-dev ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY h2o /src/h2o
RUN cmake -S /src/h2o -B /build -DCMAKE_BUILD_TYPE=Release -DWITH_MRUBY=OFF -DCMAKE_INSTALL_PREFIX=/opt/h2o \
    && cmake --build /build -j"$(nproc)" --target h2o && cmake --install /build

FROM ubuntu:24.04
RUN apt-get update -q && apt-get install -y -q --no-install-recommends libssl3 zlib1g libbrotli1 libuv1 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /opt/h2o /opt/h2o
ENTRYPOINT ["/opt/h2o/bin/h2o"]
