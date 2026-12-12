# The admin API

The admin API lets a person, a script or an AI agent read the configuration
in force, check a new one and see what it would change, apply it, roll back,
and see how the server is doing, all without a restart (v1 spec, sections 3.8
and 3.12). It speaks JSON over HTTP on a listener of its own.

## Turning it on

It is off unless the global block names an address:

```
global
    admin 127.0.0.1:2019
```

On a loopback address (`127.0.0.1`, `localhost`, `[::1]`) anyone who can
open a connection on the machine can use it, as with Caddy's admin endpoint.
Any other address needs a bearer token, read from a file of at least 16
characters:

```
global
    admin 10.0.0.2:2019 token_file /etc/allium/admin.token
```

Every request then needs `Authorization: Bearer TOKEN`. Requests with a `Host`
other than the admin address, and requests from a web page (an `Origin` header
that is not the admin address), are refused with 403, so a page in a browser
can't reach the API, even through DNS rebinding.

The API can also listen on a Unix socket, which only processes allowed by the
socket file's permissions can open; it needs no token:

```
global
    admin unix:/run/allium/admin.sock
```

Clients send `Host: localhost`, as `curl --unix-socket /run/allium/admin.sock
http://localhost/status` does, and `allium reload` and `allium stop` find the
socket from the configuration. The socket file is made with the process's
umask; put it in a directory only the right users can enter.

## Endpoints

| Method and path | Does |
|---|---|
| `GET /` | the dashboard (below) |
| `GET /config` | the configuration in force, as JSON (the structured model of spec section 4.5) |
| `GET /config/text` | the text it was loaded from |
| `POST /config` | checks the configuration in the body (`allium.conf` text, or the JSON model) and puts it in force |
| `GET /config/KIND/KEY` | one block as JSON: KIND is `sites`, `upstreams`, `chains` or `streams` |
| `PUT /config/KIND/KEY` | puts the block in the body (text or JSON) in place of that one, or adds it |
| `DELETE /config/KIND/KEY` | removes that block |
| `POST /config?dry_run=1` | only checks it, and shows what would change |
| `POST /reload` | loads the configuration file again, as `SIGHUP` does |
| `POST /stop` | finishes the requests in flight and stops, as `SIGTERM` does |
| `GET /history` | the last configurations put in force (ten, or `history N` in the global block) |
| `POST /rollback/ID` | puts configuration `ID` of the history in force again |
| `GET /status` | version, uptime, ports, backend health and certificates |
| `POST /cache/purge` | removes cached replies: `{"key": "..."}` or `{"prefix": "..."}` |
| `GET /metrics` | the Prometheus metrics, as on the `metrics` listener |

A configuration is checked in full before it replaces the running one, the
same way as `allium check` and a reload. A change that needs a restart (the
listening ports, `client_ca`, stream blocks) is refused with 409 and the
reason. A configuration sent to the API can't use `include`, since nothing is
read from disk; and it is not written to the configuration file, so a later
`SIGHUP`, `POST /reload` or a change seen by `watch on` goes back to the
file.

## Changing one block

`/config/KIND/KEY` reads, replaces or removes one block of the
configuration in force, so an agent can change one site without sending
the whole file. A site or stream is named by one of its addresses: as
written (`https://shop.example.com`), as `HOST:PORT`, or by its host alone.
An upstream or chain is named by its name:

```
printf 'upstream api\n    server 10.0.0.5:8080\n    server 10.0.0.6:8080\n' |
    curl -X PUT --data-binary @- http://127.0.0.1:2019/config/upstreams/api
curl -X DELETE http://127.0.0.1:2019/config/sites/old.example.com
```

The body of a `PUT` holds exactly that one block, as text or as JSON in the
shape `GET` returns. The whole configuration is then checked and put in
force as with `POST /config`, with the same answer; `?dry_run=1` only
checks it and shows the lines that would change. A body whose block has a
different key is refused with 400, and a key with no block with 404.

## Configuration as JSON

`POST /config` and `PUT` take the structured model (spec section 4.5) as
well as text: a body that starts with `{` is JSON in the shape
`GET /config` returns, with every field present except the positions
(`at`), which may be left out. Allium writes the model out as
`allium.conf` text and reads that again, so JSON is checked by exactly the
rules a file is, and the history keeps the text.

## Checking a change first

A dry run answers with the lines that would change:

```
$ curl -s -X POST --data-binary @new.conf 'http://127.0.0.1:2019/config?dry_run=1'
{"ok":true,"applied":false,"diff":["-     respond 418 \"short and stout\"","+     respond 418 \"tall\""]}
```

Without `dry_run`, the answer also has the configuration's history `id`. An
error answers with `"ok": false` and an `errors` list, each naming the line
and column:

```
{"ok":false,"errors":["allium.conf:2:5: unknown setting \"nonsense\"..."]}
```

## Rolling back

`GET /history` lists the configurations put in force, oldest first:

```
[{"id":1,"at":"2026-12-04T10:00:00.000Z","source":"start","lines":42},
 {"id":2,"at":"2026-12-04T10:05:12.311Z","source":"api","lines":43}]
```

`POST /rollback/1` puts configuration 1 in force again; it becomes a new
entry (`"source": "rollback 1"`). The history lives in memory and starts again
when Allium restarts.

## Status

```
$ curl -s http://127.0.0.1:2019/status
{"version":"0.1.0","ail":"...","uptime_seconds":3600,"reloads":2,"in_flight":3,
 "config_id":3,"ports":[{"port":443,"tls":true}],
 "backends":[{"backend":"http://10.0.0.5:8080","up":true,"active":1,"failures":0}],
 "certificates":[{"names":["example.com"],"source":"auto","not_after":"..."}]}
```

`not_after` is `null` for a certificate that has not been obtained yet.

## Dashboard

Opening the admin address in a browser (`http://127.0.0.1:2019/`) shows the
dashboard: requests a second per site with a two-minute graph, totals and
`5xx` counts, backend health, certificates and their expiry, and the sites
and routes in force. It updates every two seconds from `/status`,
`/metrics` and `/config`, so it shows nothing the API doesn't. With a
`token_file`, the page asks for the token once and keeps it for the browser
tab. It may run only its own script, reach only the admin listener, and
can't be framed by another site.

## Configuration from providers

Sites can also come from a service that knows what should be served, as
with Traefik's providers:

```
global
    provider http https://config.internal/allium every 10s
    provider consul http://127.0.0.1:8500 key allium/config
    provider etcd http://127.0.0.1:2379 key allium/config
    provider redis redis://:PASSWORD@10.0.0.9:6379/0 key allium/config
```

| Provider | Address | What is read |
|---|---|---|
| `http` | a URL | the body of a `GET` |
| `consul` | Consul's HTTP API | the value at `key` (`GET /v1/kv/KEY?raw`) |
| `etcd` | etcd's HTTP gateway (v3) | the value at `key` (`POST /v3/kv/range`) |
| `redis` | `HOST:PORT`, `redis://[[USER]:PASSWORD@]HOST[:PORT][/DB]`, or `rediss://...` for TLS | the string at `key` (`GET`) |
| `docker` | the Docker Engine API over HTTP | the labels of the running containers (below) |
| `kubernetes` | none in a pod, or the API server's URL | the Ingress resources, Gateway API HTTPRoutes and their TLS secrets (below) |

`key` is `allium/config` unless set. A key that is not set is an empty
configuration.

A `rediss://` address reaches Redis over TLS, checking its certificate
against the system's roots. A provider line takes a block with the same
TLS settings as a backend, for a private CA, a name to check other than the
host, or a client certificate:

```
global
    provider redis rediss://:PASSWORD@10.0.0.9:6380/0 key allium/config
        tls_ca /etc/allium/redis-ca.pem
        tls_server_name redis.internal
        tls_client /etc/allium/redis-client.pem /etc/allium/redis-client.key
```

The endpoint, or the value at the key, holds sites, routes, upstreams, chains and stream blocks,
as `allium.conf` text or as the JSON model `GET /config` gives. They are
added to the file's own; the file keeps the global block, so an endpoint
can't change who Allium runs as or where this API listens. Allium reads every
endpoint once before it opens its ports, all at the same time so a slow or
unreachable provider delays the start by its own wait only, then each one
every `every` (10 seconds).
A changed answer goes in force the way a reload does: checked in full,
refused and logged when it has a problem, applied without dropping a
connection. When a provider can't be reached, its last good answer stays.
The history above records the configurations Allium was given; each one is
served with the providers' current answers added. Adding or removing a
`provider` line needs a restart.

### Docker

```
global
    provider docker unix:/var/run/docker.sock
```

Each running container with an `allium.host` label is served:

| Label | Meaning |
|---|---|
| `allium.host` | Site addresses, comma-separated, as in the file: `app.example.com`, `http://app.internal:8080`. Required. |
| `allium.port` | The container port to send to. Default: the lowest TCP port it exposes. |
| `allium.path` | A route path such as `/api/*` (a `*` only at the end, as in the file). Default: the whole site. |
| `allium.network` | The network whose address is used. Default: the first. |
| `allium.enable` | `false` leaves the container out. |

Containers with the same addresses and path form one group of backends,
so replicas share the load. Label values are checked before they reach the
configuration; a container whose labels are not plain addresses, paths and
numbers is left out and logged. Allium only reads `GET /containers/json`,
but the Docker socket gives whoever can open it control of the host, so
where that matters, put a socket proxy in front that allows only that
request and name it instead: `provider docker http://127.0.0.1:2375`. Any
provider's address may be a Unix socket, `unix:/path/to.sock`, except
Redis.

### Kubernetes

Run in a pod, Allium needs only the provider line:

```
global
    provider kubernetes
```

With no address, it reaches the API server the way every in-cluster client
does: `KUBERNETES_SERVICE_HOST` and `KUBERNETES_SERVICE_PORT` over HTTPS,
with the pod's service-account token and CA from
`/var/run/secrets/kubernetes.io/serviceaccount`, checking the server's
certificate for `kubernetes.default.svc`. The token is read again at every
poll, so the projected tokens the kubelet rotates keep working. The service
account needs `get` and `list` on `ingresses`, `gateways`, `httproutes` and
`referencegrants`, and `get` on the `secrets` that TLS entries name.

An address names the API server instead. `https://HOST[:PORT]` is read
over HTTPS, with the service-account token and CA when they are mounted;
`http://` or `unix:` addresses are read as they are, such as `kubectl proxy`
beside Allium. The provider's block can name a token or tune TLS, with the
same `tls_*` settings as a backend:

```
global
    provider kubernetes https://k8s.example.com:6443 every 30s
        token_file /etc/allium/k8s-token
        tls_ca /etc/allium/k8s-ca.pem
        cluster_domain k8s.internal
```

Allium reads `networking.k8s.io/v1` Ingress resources whose
`ingressClassName` is `allium` or unset. Each rule's host becomes a site
(with automatic HTTPS), each path a route, and each backend the service's
full cluster name, `SERVICE.NAMESPACE.svc.cluster.local:PORT`. A `Prefix`
path matches itself and everything under it; `Exact` matches itself. Service
ports must be numbers. Names are written in full because Allium's resolver
does not apply resolv.conf's `search` list; the cluster domain is the one
that list names (`svc.DOMAIN`), `cluster.local` without one, or
`cluster_domain` in the provider's block.

An Ingress's `tls` entries are honoured: each names a `kubernetes.io/tls`
secret in the Ingress's namespace and the hosts it serves. Allium reads the
secret, writes its certificate and key under the storage directory
(`STORAGE/kubernetes/`, the key readable by Allium alone), and serves those
hosts with it instead of an ACME certificate. A wildcard host such as
`*.example.com` covers one more label. A secret that changes is picked up
at the next poll and loaded without a restart; one that can't be read is
logged, and its hosts keep automatic HTTPS.

Gateway API resources (`gateway.networking.k8s.io/v1`) are read too. An
HTTPRoute attached to a Gateway whose `gatewayClassName` is `allium` is
served: its `hostnames` (or, without them, its Gateway listeners'
hostnames) become sites, each rule's `PathPrefix` or `Exact` path match a
route, and the rule's `backendRefs` an upstream block whose servers carry
the refs' weights, so a 90/10 canary split works as written. Rules with
filters, or matches on headers, query parameters or methods, are passed over
with a message for now. A listener with a `hostname` and
`tls.certificateRefs` serves its hosts with the secret it names, as an
Ingress `tls` entry does. A secret in another namespace is used only when a
ReferenceGrant in that namespace lets Gateways from the Gateway's namespace
refer to it (to every Secret there, or to that one by name); otherwise the
listener's hosts keep automatic HTTPS and the refusal is logged. A cluster without the Gateway API installed serves its Ingress
resources alone.

### Ports and certificates

A provider can add sites, routes and backends but not listening ports, so
the file must already open the ports its sites use: for HTTPS sites, any
HTTPS site in the file opens 80 and 443. Names a provider or a reload adds
get their automatic certificates within seconds, without a restart.

## Not built yet

- Watching a key instead of reading it on a timer.
