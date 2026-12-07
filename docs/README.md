# Allium documentation

Start with the [README](../README.md) for what Allium is and where it stands.

| Document | Read it to |
|---|---|
| [v1-spec.md](v1-spec.md) | learn what v1 contains, how it is configured and built, and the performance bar it must clear |
| [install.md](install.md) | install the static binary or run the container image, and build and check both yourself |
| [cli.md](cli.md) | use the `allium` command: its commands, options and exit codes |
| [config.md](config.md) | write `allium.conf`: sites, routes, automatic HTTPS, values, and every setting |
| [serving.md](serving.md) | run Allium: how requests find their site, static files, HTTPS and HTTP/2, compression, logs, reloads and limits |
| [proxy.md](proxy.md) | proxy to backends: balancing, retries, health checks, connection reuse and the headers sent |
| [ai.md](ai.md) | run Allium as an AI gateway: token streams, model backends, token quotas, the semantic cache, the MCP gateway and AI crawler controls |
| [assistant.md](assistant.md) | understand a configuration or a single request with `allium explain`, and get settings for a goal or a review with `allium suggest` |
| [nginx-import.md](nginx-import.md) | move from nginx with `allium import`, see what maps to what, and how the conversion is checked against nginx |
| [../examples/](../examples/README.md) | start from a complete configuration: a static HTTPS site, a single-page app with an API, a load balancer, a PHP site, a stream proxy |
| [development.md](development.md) | build Allium, run its tests, find your way around the code, and contribute |
| [extensions.md](extensions.md) | add your own middleware or configuration provider in AIL, and build an Allium that includes it |
| [admin-api.md](admin-api.md) | read, check, apply and roll back the configuration of a running server, and see its status |
| [automatic-https.md](automatic-https.md) | learn how Allium gets and renews certificates, where it stores them, and what happens when renewal fails |
| [benchmarks.md](benchmarks.md) | see how Allium is compared with nginx and the other servers, run the comparison, and read the results |

Every change that alters behaviour updates these documents in the same pull
request, so they always describe the code on `main`.
