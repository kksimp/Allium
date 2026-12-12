# Allium

Allium is a web server, reverse proxy and load balancer written entirely in
[AIL](https://github.com/kksimp/ail). It aims to replace nginx on the day v1
ships, with Caddy's automatic HTTPS and Traefik's live configuration built in,
and to be safer than all three: AIL is memory-safe and Allium links no C.

```
# allium.conf
example.com, www.example.com
    root /srv/site
    redirect www.example.com -> example.com

api.example.com
    proxy /v1/* -> app1:8080, app2:8080
        balance least-conn
```

## Status

Allium is early in development and not ready for use. The scope of v1 is fixed
in the [v1 specification](docs/v1-spec.md); the work is ordered in milestones,
and none of them is a release.

| Milestone | Contents | State |
|---|---|---|
| M0 Skeleton | layout, `allium` command, test and benchmark harnesses | built |
| M1 Config | grammar, parser, validation, `check`, `fmt`, `import` | built |
| M2 Static server | HTTP/1.1, static files, sendfile, logs, graceful reload | built |
| M3 TLS and HTTP/2 | TLS 1.3 and 1.2, SNI, HTTP/2 | built |
| M4 Proxy | load balancing, health checks, retries, connection reuse | built, with DNS service discovery (SRV, A and AAAA), WebSocket (over HTTP/1.1, HTTP/2 and HTTP/3), FastCGI (PHP-FPM), SCGI, uwsgi, h2c, gRPC and gRPC-Web backends, HTTP/3 backends (`h3://`), backends over TLS (with their own CA, name and client certificate) and on Unix sockets, and TCP and UDP streams |
| M5 Middleware | authentication, rate limits, CORS, error pages, compression | built: basic, API key, JWT, forward and OpenID Connect login; IP and country rules; rate and connection limits; templated error pages; the AI gateway (token streams, token quotas, semantic cache, MCP gateway, AI crawlers) |
| M6 Automatic HTTPS | ACME (HTTP-01, DNS-01 for wildcards), renewal, a local CA | built, with certificates shared by a cluster (a shared directory, or Redis, Consul or etcd) and DNS-01 through Cloudflare, RFC 2136, deSEC, DigitalOcean, Route 53 or a command, and on-demand certificates guarded by an `ask` URL |
| M7 Dynamic config | admin API, metrics | built: the admin API (dry run, rollback, status, purge), the dashboard, file watch, Prometheus metrics and OpenTelemetry tracing, and the HTTP, Consul, etcd, Redis (with TLS), Docker and Kubernetes (Ingress and Gateway API, in-cluster over HTTPS, TLS secrets) providers |
| M8 HTTP/3 | QUIC, HTTP/3, Alt-Svc | built, off by default while it is new (`http3 on`): the QUIC handshake, packet protection, loss recovery and flow control, key updates, Retry, session resumption and 0-RTT with replay protection (`http3_early_data`), connection migration, path MTU discovery, stateless resets, a graceful stop (GOAWAY), HTTP/3 with a QPACK dynamic table for request headers, Alt-Svc, and WebSockets over HTTP/3; HTTP/3 to backends too (`h3://`); tested against aioquic (`tests/h3/run.sh`, `tests/h3/upstream.sh`) |
| M9 Migration and ops | `allium import`, services, binary upgrade, extensions, the configuration assistant | partly built: `allium import`, `allium service` (systemd, launchd), extensions (`allium build --with`), `allium explain` and `allium suggest`, reproducible static binaries for Linux, macOS and Windows and a container image (`tools/release.sh`, `tools/docker.sh`, not yet published); binary upgrade waits on kksimp/ail#2314 |
| M10 Gate | every benchmark row, the nginx acceptance suite, docs | the nginx acceptance suite passes: the five reference nginx configurations, converted by `allium import`, give the same answers as nginx (`tests/nginx/run.sh`), and so do the hand-written [examples](examples/); the benchmark gate is not run yet |

v1 ships only when Allium matches or beats the fastest existing tool on every
row of the [benchmark table](docs/benchmarks.md).

## Try it

You need Linux or macOS with `git`, `bash` and `curl`. The first run builds the
pinned AIL toolchain, which takes a few minutes.

```sh
git clone https://github.com/kksimp/Allium && cd Allium
tools/test.sh                        # builds .build/allium and runs every test
.build/allium version
.build/allium check tests/cli/data/minimal.conf
```

`allium run` serves static files, proxies to backends and gets its own
certificates; `allium check`, `allium fmt` and `allium import nginx.conf`
work too. `allium explain` says in plain language what a configuration, or
one request to it, does, and `allium suggest rate limit the api` gives the
lines for a goal, all offline. A setting that is not built yet stops `run` with its line, so
nothing is silently ignored. Today every connection holds an operating-system
thread, so Allium is not yet suitable for many concurrent clients (see
[docs/serving.md](docs/serving.md#concurrency)). The commands are described
in [docs/cli.md](docs/cli.md).

```sh
printf ':8080\n    files .\n' > allium.conf
.build/allium run                    # then: curl http://localhost:8080/README.md
```

## Documentation

- [docs/README.md](docs/README.md) is the index.
- [docs/install.md](docs/install.md): the static binaries and the container image, and how to build both.
- [docs/config.md](docs/config.md): the configuration format and every setting.
- [docs/serving.md](docs/serving.md): running Allium: sites, static files, HTTPS, logs and reloads.
- [docs/proxy.md](docs/proxy.md): the reverse proxy and load balancer, WebSocket, LLM backends, the MCP gateway, FastCGI, SCGI and uwsgi.
- [docs/ai.md](docs/ai.md): the AI gateway: model backends, token quotas per key, the semantic cache, the MCP gateway and AI crawler controls.
- [docs/admin-api.md](docs/admin-api.md): changing a running server's configuration, with dry runs and rollback.
- [docs/assistant.md](docs/assistant.md): `allium explain` and `allium suggest`, the offline configuration assistant.
- [docs/nginx-import.md](docs/nginx-import.md): moving from nginx with `allium import`, and how it is checked against nginx.
- [examples/](examples/README.md): five complete configurations, from a static HTTPS site to a PHP site and a stream proxy.
- [docs/v1-spec.md](docs/v1-spec.md): what v1 contains and how it is measured.
- [docs/development.md](docs/development.md): building, testing and the layout of the code.
- [docs/benchmarks.md](docs/benchmarks.md): how Allium is compared with other servers, and the latest numbers.

## Security

Allium has had no independent security audit. Its TLS, QUIC, ACME and
cryptography code, and the AIL code underneath it, are unaudited. See
[SECURITY.md](SECURITY.md) to report a problem.

## Licence

[GNU Affero General Public License v3.0](https://www.gnu.org/licenses/agpl-3.0.html).
