# Serving

`allium run` reads `allium.conf`, opens a listener for every port its sites
name, and answers requests until it is stopped. This page describes what the
server does today: how a request finds its site and route, how files are
served, HTTPS and HTTP/2, compression, logs, reloads and limits. The reverse
proxy has a page of its own, [proxy.md](proxy.md).

```
example.com, www.example.com
    root /srv/site
    files
    compress gzip, br, zstd
    expires 1h
    log /var/log/allium/site.log format json

:8080
    tls off
    files /var/www
```

## What is built so far

Allium is being built milestone by milestone (v1 spec, section 6), and the
configuration format already describes all of v1. A setting that is read but
not served yet is never ignored: `allium run` refuses the file and names each
such line, so a rule you wrote is either enforced or reported.

```
allium.conf:3:5: "limit" is not built yet; remove it to run this configuration
allium: allium.conf uses settings this build of Allium can't serve yet
```

| Area | Built | Not built yet |
|---|---|---|
| Protocols | HTTP/1.0 and HTTP/1.1 (keep-alive, pipelining, chunked bodies, `100 Continue`), HTTP/2 over TLS and cleartext (h2c with prior knowledge or by `Upgrade`), WebSocket proxying, h2c, gRPC (cleartext and over TLS) and gRPC-Web backends, streamed request bodies (`stream_requests`), PROXY protocol headers from a load balancer, on plain and TLS ports (`proxy_protocol on`), HTTP/3 (`http3 on`, new) with session resumption and 0-RTT (`http3_early_data`), WebSocket over HTTP/2 and HTTP/3 (extended CONNECT, new) | |
| TLS | TLS 1.3 and TLS 1.2 (`protocols tls1.3` for 1.3 only), many certificates chosen by SNI, ECDSA and RSA, session resumption, certificate files, automatic certificates (HTTP-01, TLS-ALPN-01, and DNS-01 for wildcards through Cloudflare, RFC 2136, deSEC, DigitalOcean, Route 53 or a command of your own), client certificates (`client_ca`), OCSP stapling, on-demand certificates guarded by an `ask` URL, a local CA for `localhost`, IP addresses and `tls internal`, TLS to backends (`tls_verify`, `tls_ca`, `tls_server_name`, client certificates) | |
| Sites and routes | hosts, wildcards and catch-all ports; exact, prefix, pattern and `when` routes; `rewrite`; `chain` blocks and `use` | |
| Handlers | `files`, `respond`, `redirect`, `proxy`, `mcp`, `fastcgi`, `scgi`, `uwsgi`, `stream` blocks (TCP and UDP), backends on Unix sockets | |
| Middleware | `allow`, `deny`, `allow_countries`, `deny_countries` (`geoip`), `methods`, `maintenance`, `replace`, `trusted_proxies`, `crawlers`, `auth`, `limit`, `tokens`, `cors`, `rewrite`, `cache` (in memory and on disk, and `semantic` for model replies), `errors`, `header`, `expires`, `hsts`, `compress` | |
| Operations | access logs, the error log (`error_log`), reload on `SIGHUP` or when the file changes (`watch`), graceful stop, `bind` (one local address for every port), `backlog` and `reuse_port`, Prometheus `metrics`, OpenTelemetry `tracing`, the [admin API](admin-api.md) and its dashboard, `allium reload` and `allium stop`, `allium service` (systemd and launchd), `user` (giving root up after binding) | binary upgrade with socket handoff (waits on a child process that outlives Allium, [kksimp/ail#2314](https://github.com/kksimp/ail/issues/2314)) |

A `use NAME` line is replaced, where it stands, by the settings of chain
`NAME` (and of the chains that one uses), so a chain's middleware applies as
if it were written in place.

The settings in the "not built" column stop `allium run` with the message
above.

## Starting, reloading and stopping

```sh
allium run                     # allium.conf in this directory
allium run /etc/allium/allium.conf
```

`run` checks the whole file first, exactly as `allium check` does, and exits
with code 1 if anything is wrong. Once the listeners are open it prints
`allium: serving FILE on ADDRESSES` to standard error.

- **Reload:** send `SIGHUP` (`kill -HUP PID`). Allium reads and checks the
  file again; if it is valid, each connection switches to the new
  configuration at its next request, and nothing is dropped. A file with an
  error is refused and the running configuration stays. Changing which ports
  are listened on needs a restart. With `watch on` in the global block,
  saving the file (or a file it includes) reloads it the same way, within
  about a second. The [admin API](admin-api.md) does the same over HTTP,
  with dry runs and rollback, and `allium reload` asks for it from the
  command line on any platform.
- **Running as root:** `user NAME [group GROUP]` in the global block lets
  Allium start as root, open its ports (80 and 443 need root on most Unix
  systems), and then run on as `NAME`. Everything after that runs as that
  user: the storage directory, log files and certificate files must be
  writable or readable by it. A TLS port still waiting for its first
  certificate opens at start with a stand-in from the local CA, since it
  could not be opened later. Not available on Windows.
- **Stop:** send `SIGINT` or `SIGTERM`. Allium stops accepting connections,
  lets the requests in flight finish for up to `grace` (10 seconds by
  default), and exits. `allium stop` does the same through the admin API.

## How a request finds its site

Each port has its own sites. For a request on a port, Allium takes the host
from the `Host` header (or the HTTP/2 `:authority`), without its port and in
lower case, and picks:

1. the site that names that host exactly;
2. otherwise the site with the longest matching wildcard (`*.example.com`
   matches `api.example.com`, not `example.com`);
3. otherwise the site written with only a port (`:8080`), which answers every
   other host;
4. otherwise nothing: `404` on plain HTTP, `421 Misdirected Request` over TLS.

A site named by a domain also gets port 80, where every request is redirected
to HTTPS (`301` for `GET` and `HEAD`, `308` for the rest, so a form post keeps
its method). A plain site that names the same host on port 80 wins over the
redirect.

Inside the site, the route is chosen by the rules in
[config.md](config.md#which-route-wins), and its settings (its own, then its
parents') decide what happens.

A `rewrite` in force for that route changes the path first, and the route
is chosen again for the new one, as nginx's `rewrite ... last` does:

```
rewrite /blog/* -> /posts/{1}
rewrite ~ ^/u/(\d+)$ -> /user?id={1}
```

`{1}` to `{9}` are a pattern's groups, or for a prefix the rest of the path
after it. A target with a `?` replaces the query; otherwise the query is
kept. The first matching line applies; more than ten rewrites for one
request is a loop and gets `500`.

## Behind a load balancer or CDN

When Allium sits behind another proxy, every connection comes from that
proxy, so the client's own address has to be read from a header the proxy
adds. `trusted_proxies` names the proxies whose header is believed:

```
global
    trusted_proxies 10.0.0.0/8, 2001:db8::/32
    client_ip_header X-Forwarded-For
```

A request from one of those ranges takes its client address from
`client_ip_header` (`X-Forwarded-For` unless set; `CF-Connecting-IP` or
`X-Real-IP` for proxies that send those, or `Forwarded`, whose `for=`
values are read). The addresses are read from the
right, passing over trusted ones, so a client can't slip in an address of
its own choosing at the left. That address is then the one that `allow`,
`deny`, `limit`, `when ip`, `{remote_ip}`, access logs and backends see. A
request from anywhere else keeps its connection's address, and the forwarding
header it sent is dropped. `private` stands for the loopback, private and
link-local ranges, which suits a load balancer on the same network.

## Countries

```
global
    geoip /var/lib/GeoIP/GeoLite2-Country.mmdb

shop.example.com
    deny_countries KP, IR
    header X-Country {country}
    /eu/*
        allow_countries DE, FR, NL, IE
        proxy -> 10.0.0.8:8080
```

`geoip` names a MaxMind DB file: GeoLite2 or GeoIP2, Country or City.
Allium reads it with its own reader at start and on each reload, so
updating the file (with `geoipupdate`, say) takes a reload. Each request is
looked up once, by its client address (the real one behind
[trusted proxies](#behind-a-load-balancer-or-cdn)). `deny_countries`
answers `403` to clients from the listed countries, and `allow_countries`
answers `403` to everyone else, including addresses the database doesn't
know. Codes are ISO 3166 two-letter codes, in any case. `{country}` gives
the code to headers, `when` routes and log templates, and is empty when the
address isn't in the database. The database is the one licensed piece: it
comes from MaxMind under their terms, not with Allium.

## The order of work for one request

1. **Access rules.** `deny` ranges get `403`; once any `allow` is set, only
   its ranges get in.
2. **AI crawlers** are let through, refused (`403`) or asked to pay (`402`).
3. **CORS preflights** from an allowed origin are answered (`204`).
4. **Authentication** lets the request in as a user, or refuses it (`401`).
5. **Rate limits** delay or refuse the request (`429`, or the line's
   `status`).
6. **Host and path redirects** (`redirect www.example.com -> example.com`,
   `redirect /old -> /new`).
7. **The semantic cache** answers a model request it has seen, and **token
   quotas** refuse a key whose budget is spent (`429`); see [ai.md](ai.md).
8. **The cache** answers, or **the handler** produces the reply: `files`,
   `respond`, a `redirect` with no `from`, `proxy` or `mcp`. A route with
   no handler of its own uses its parent's; with none at all, the reply is
   `404`.
9. **On the way out:** an `errors` page replaces a listed error, the CORS
   headers are added, then `expires`, `hsts` (HTTPS only), `header` (set,
   add another with `+Name`, or remove with `-Name`), and `compress`.

A handler may instead **route the request again** with a new path: the last
entry of `try`, and a directory's index file, are internal redirects, as in
nginx. The request then starts over at step 1 with the new path (keeping the
client's original `{uri}`, and without counting against rate limits twice);
more than ten rounds is a loop, answered with `500`.

## AI crawlers

`crawlers block` refuses AI crawlers (`403`), `crawlers pay` asks them to pay
(`402`), and per-crawler `allow`, `block` and `pay` lines refine that.
`robots on` serves a matching `/robots.txt`, `llms_txt FILE` serves
`/llms.txt`, and `ranges FILE` refuses clients that claim to be a crawler
from outside its published addresses. See [ai.md](ai.md#ai-crawlers).

## Authentication

```
/admin/*
    auth basic /etc/allium/users realm Admin
/api/*
    auth keys /etc/allium/api-keys
/app/*
    auth jwt /etc/allium/jwt-public.pem issuer https://login.example.com
/internal/*
    auth forward http://127.0.0.1:9091/verify
/team/*
    auth oidc https://accounts.google.com client 1234.apps.googleusercontent.com secret /etc/allium/google.secret callback /team/.callback
```

A request that passes goes on as its user: `{remote_user}` in placeholders,
and the user field of the access log. Credential files are read again when
they change, so editing one needs no reload.

- **`basic FILE`** (RFC 7617) checks `USER:HASH` lines. `HASH` is
  `$pbkdf2-sha256$ROUNDS$SALT$KEY`, the format Python's passlib writes;
  `allium hash-password` makes one from a password on standard input. A
  successful check is remembered for five minutes, so a browser that sends
  the password with every request pays for the slow hash once. A refusal is
  `401` with `WWW-Authenticate: Basic realm="..."`.
- **`keys FILE`** checks the `X-API-Key` header (or `header NAME`), or a
  `Bearer` token, against `NAME:KEY` lines, or `NAME:sha256:HEX` to keep
  only the key's SHA-256. Every line is compared in constant time.
- **`jwt KEY`** checks a `Bearer` token. A PEM public key in `KEY` means
  ES256 (P-256) or EdDSA (Ed25519); any other file is an HMAC secret
  (HS256, HS384, HS512). The algorithm is fixed by the key, never by the
  token. `exp` and `nbf` are checked with 30 seconds of leeway, and `iss`
  when `issuer` is set. The user is the `sub` claim.
- **`forward URL`** asks another service. It gets a `GET` with
  `X-Forwarded-Method`, `-Proto`, `-Host`, `-Uri` and `-For`, and the
  client's `Authorization` and `Cookie`. A `2xx` lets the request in (as
  its `Remote-User` header, when it sends one); anything else, such as a
  `302` to a login page, goes to the client as the service wrote it, with
  its `Location`, `WWW-Authenticate` and `Set-Cookie`.
- **`oidc ISSUER client ID secret FILE`** signs visitors in with an
  OpenID Connect provider (Google, Microsoft Entra ID, Okta, Keycloak,
  Authentik and the rest). See below.

### OpenID Connect login

A visitor with no session is sent to the provider with the authorization
code flow and PKCE. The provider sends them back to the callback path,
Allium trades the code for an ID token, and the visitor gets a session
cookie and returns to the page they asked for. Later requests pass as the
token's `email` claim.

| Option | Default | What it does |
|---|---|---|
| `scope S` | `"openid email"` | The scopes asked for. |
| `claim NAME` | `email` | The claim that names the user (`sub` when it is missing). |
| `session D` | `12h` | How long a session lasts. |
| `callback PATH` | `/.allium/oidc/callback` | Where the provider sends visitors back. Register `https://HOST` + this path with the provider. It must be inside the area the `auth` line covers. |
| `logout PATH` | `/.allium/oidc/logout` | Ends the session and redirects to `/`. |

- The provider's endpoints come from `ISSUER/.well-known/openid-configuration`,
  read once an hour. The issuer must be `https://`; plain `http://` is
  allowed only on this machine (`127.0.0.1`, `localhost`, `[::1]`).
- The ID token comes straight from the token endpoint over TLS, so the
  provider's certificate vouches for it, as OpenID Connect Core 3.1.3.7
  allows; its signature is not checked. Its issuer, audience, expiry and
  nonce are. A token whose `email_verified` is `false` is refused when the
  user is the `email` claim.
- The session cookie, `allium_session`, is `HttpOnly`, `SameSite=Lax` and
  (over HTTPS) `Secure`. It is sealed with ChaCha20-Poly1305 under a key derived
  from the client secret, so it can't be read or forged, and every Allium
  with the same secret accepts it.
- A request other than `GET` or `HEAD` without a session gets `401`, not a
  redirect.
- Anyone the provider signs in gets in. To admit only your organization,
  restrict the application at the provider (an internal Google Workspace
  app, a single Entra ID tenant, a Keycloak realm).

Password hashes use PBKDF2-SHA256 with 20,000 rounds by default. That is
fewer than OWASP's advice of 600,000, because AIL's PBKDF2 is not yet fast
enough for that many on each new login
([kksimp/ail#2265](https://github.com/kksimp/ail/issues/2265)); pass
`--rounds` to choose more. The cryptography is AIL's own and unaudited.

## Rate limits

```
api.example.com
    limit 100/min per ip burst 20
    limit 10/s per key nodelay
    limit 1000/hour per header X-Tenant
```

Each `limit` line counts requests per key: the client's address (`ip`), the
`host`, a header's value, or the API key (`key`: `X-API-Key`, or a
`Bearer` token, else the client's address), or the signed-in `user` (the
name `auth` let in: a basic user, an API key's name, a JWT's `sub` or forward
auth's `Remote-User`; the client's address for anyone not signed in). A
request without the header a line counts by is not limited by that line.

A line allows `RATE`, plus `burst` more at once (none by default). Requests
are spaced out at the rate: one that comes early, but within the burst,
waits for its turn, as nginx's `limit_req` does, unless `nodelay` lets it
through at once. One beyond the burst gets `429 Too Many Requests` with
`Retry-After`, or the status the line names (`status 503`, nginx's choice). Several lines all apply; the first refusal wins. The counts
live in memory, are kept across reloads, and are not shared between
machines.

## CORS

```
/api/*
    cors https://app.example.com, https://admin.example.com
        methods GET, POST, DELETE
        headers Content-Type, Authorization
        expose X-Request-Id
        credentials on
        max_age 1h
```

`cors` lists the origins whose pages may call the route (`*` for any).
A preflight (`OPTIONS` with `Access-Control-Request-Method`) from one of
them is answered `204` with the allowed `methods` (`GET, HEAD, PUT, PATCH,
POST, DELETE` by default), `headers` (by default those the browser asked
for), `credentials` and `max_age`. Other requests from them get
`Access-Control-Allow-Origin` on the reply, and `expose` lists the reply
headers their pages may read beyond the basic ones
(`Access-Control-Expose-Headers`). With `credentials on`, the
origin is echoed instead of `*`, as browsers require. A request from any
other origin is served as usual, without CORS headers, so the browser keeps
the reply from the page. `cors off` turns off a parent's setting.

## Caching

```
api.example.com
    /v1/catalog/*
        cache
            size 256mb
            ttl 1s
            stale 1m
        proxy -> app:8080
```

`cache` keeps replies in memory, keyed by `{method}{host}{uri}` unless
`key` says otherwise (`key {method}{host}{path}{header.Accept-Language}`).
Only `GET` is cached unless `methods` lists more.

A reply is kept for as long as its `Cache-Control` says (`s-maxage`, then
`max-age`), or its `Expires`, or else for `ttl` (no default: without `ttl`,
only replies that state their freshness are kept). It is not kept when it
says `no-store`, `no-cache` or `private`, sets a cookie, has `Vary: *`, is
larger than an eighth of `size` (64 MiB by default), or answers a request
with an `Authorization` header (unless it says `public` or `s-maxage`). A
reply with `Vary` is kept for the request headers it names, and a request
whose headers differ is a miss. When the cache is full, the least recently
used replies are dropped.

Concurrent misses on one key send one request to the handler; the others
wait for its reply (`coalesce off` turns this off). For `stale` after an
entry's freshness ends, one request refreshes it while the others get the
stale reply, and it is served in place of a `5xx` from the refresh. Every
reply through the cache has `Cache-Status` (RFC 9211): `allium; hit`,
`allium; fwd=miss; stored`, `allium; fwd=miss` or `allium; fwd=stale`, and
hits carry `Age`.

The cache lives in memory, is kept across reloads, and is not shared between
machines. Replies are kept uncompressed and compressed again for each
client. The [admin API](admin-api.md) purges entries by key or prefix.

A busy hit of up to 64 KB is sent again without another lookup, for at most a second at a
time: until its `Age` goes up, it is no longer fresh, or anything is purged. This needs a site
whose routes are chosen by path alone and use only `cache` (with `size`, `ttl`, `stale` or
`coalesce`), `proxy` and the settings that static files allow (see
[the open-file cache](#the-open-file-cache)); a request with a range, a condition or an upgrade, and a reply with
`Vary`, always take the lookup. The replies sent are the same.

`disk PATH [max SIZE]` in a `cache` block also keeps replies in files under
`PATH` (1 GiB at most by default), so they outlive a restart and the cache
can hold more than its memory `size`. A memory miss looks on disk, and a
disk hit goes back into memory. Replies up to an eighth of `max` are kept on
disk, even when too large for memory. When the files pass `max`, the least
recently used are removed. Each entry is one file, `PATH/XX/HASH`: a line of
JSON (the key, status, headers and times) followed by the body. A purge
reaches the directories used since Allium started.

A `cache` block with `semantic` is the model-reply cache of
[ai.md](ai.md#semantic-cache).

## Error pages

```
example.com
    root /srv/site
    errors 404 -> /404.html
    errors 500 502 503 504 -> /50x.html
    errors 403 -> https://example.com/denied
```

When a reply has a listed status, `PAGE` is served from `root` in its
place, keeping the status, with `Cache-Control: no-store`. A page that
can't be served leaves the original reply. A URL gets a `302` to it.

With `template`, the page's placeholders are filled in before it is sent:
`{status}`, `{status_text}` and any request placeholder (`{path}`,
`{host}`, `{request_id}`, `{country}` and the rest). Each value is
HTML-escaped. Other braces, as in CSS or scripts, are left as written. A
template is at most 1 MiB.

```
example.com
    root /srv/site
    errors 404 410 -> /error.html template
```

with `/srv/site/error.html`:

```html
<h1>{status} {status_text}</h1>
<p>Nothing at {path}. Quote {request_id} if you write to us.</p>
```

## Methods, maintenance and text replacement

```
example.com
    /api/*
        methods GET, POST
        proxy -> 10.0.0.5:8080
    /shop/*
        maintenance on retry 30m
        errors 503 -> /maintenance.html
        proxy -> 10.0.0.6:8080
    /legacy/*
        replace "http://old.example.com" "https://example.com"
        proxy -> 10.0.0.7:8080
```

- **`methods`** answers any other method `405 Method Not Allowed`, with an
  `Allow` header. `HEAD` goes with `GET`.
- **`maintenance on`** answers `503` instead of running the handler, with
  `Retry-After` when `retry` is set. Pair it with an error page for the
  message, and with a `when ip` route if staff should still get through.
  Turning it on or off is a reload, the admin API or a saved file with
  `watch on`; nothing is dropped.
- **`replace FROM TO`** changes text in the reply body, as nginx's
  `sub_filter` does. It applies to HTML, CSS, JavaScript, JSON, XML and
  plain text replies with status `200`, before compression. Bodies over
  4 MB, replies the backend already compressed, and partial replies (`206`)
  pass unchanged.

## Static files

`files` serves the directory in `root`, or the one written after it
(`files /var/www`). A path ending in `/` is a directory: its `index` files
(`index.html` by default) are tried in order, and the first that exists is
routed again under its own name, so the route for that name serves it:
`index index.php` with a `~ \.php$` route runs the script rather than send
its source. A directory requested without the slash is redirected to it, with
the query kept.

```
example.com
    root /srv/site
    files
        browse on
        hide *.bak, *.swp
        precompressed on
    index index.html, index.htm
    try {path}, {path}/, /index.html
```

| Behaviour | Default |
|---|---|
| Methods | `GET` and `HEAD`; anything else gets `405` with `Allow: GET, HEAD` |
| Hidden files | Any path segment starting with `.` gets `404`, except `.well-known` |
| `hide` patterns | Names matching a pattern (`*` and `?` wildcards) get `404` |
| Symbolic links | Followed only when they stay inside `root`; a link that leads out gets `404` |
| Paths | Decoded, then `.` and `..` resolved; a path that climbs above `/`, or holds `%00`, gets `400` |
| Directory listings | Off; `browse on` lists a directory with no index, as HTML or, for `Accept: application/json`, as JSON |
| Validators | `ETag` (from the size and modification time) and `Last-Modified`; `etag off` drops the `ETag` |
| Conditional requests | `If-None-Match` and `If-Modified-Since` give `304`; `If-Match` and `If-Unmodified-Since` give `412` when they fail |
| Ranges | One range gives `206` with `Content-Range`; several give `multipart/byteranges`; none satisfiable gives `416`; `If-Range` is honoured; more than 64 ranges are answered with the whole file |
| Precompressed files | Off; `precompressed on` serves `FILE.br`, `FILE.zst` or `FILE.gz` (in that order) when the client accepts the encoding. A symbolic link among them that leads outside `root` is ignored |
| Media types | Built in for about 70 extensions; unknown ones are `application/octet-stream`. `media_type mjs, js -> text/javascript` adds or replaces one, and `default_media_type text/plain` sets the type of an unknown extension, for a site or route |

On Linux and macOS a file body over plain HTTP/1.1 is sent with `sendfile`,
so it never passes through Allium's memory. Over TLS and on Windows it is read
and sent in 64 KiB parts.

### The open-file cache

Serving a file means checking every directory on its path for symbolic links
that leave `root`, looking for its precompressed neighbours, and looking the
file up. Allium keeps what those lookups found for a short while: whether
each request path stays inside `root`, and which paths are directories or
don't exist, so a flood of requests for missing files costs one lookup per
path.

Small files, up to 64 KiB, are kept whole: while a file's entry is trusted it
is sent from memory, with no system call besides the write, as nginx's
`open_file_cache` does. Its body, size and `ETag` come from one reading, so
they always agree; a deploy that replaces the file is seen within `valid`.
Up to 32 MiB of small files are kept. A larger file is looked up and opened
for every request, so it is never sent stale. It is on by default:

```
global
    file_cache on max 16384 valid 1s
```

`max` is how many paths are kept and `valid` how long each is trusted: a
file that appears where there was none, a small file that changes, or a link
that changes, is seen within that time. `file_cache off` asks the file system every time. The
same cache keeps static files compressed on the fly (see
[Compression](#compression)).

Over HTTP/1.1, the whole reply for such a file is kept too, for the same time, and sent
again with the current `Date` to the next plain `GET` for the path (one that keeps the
connection open and one that closes it are kept apart). This needs a site that only
serves files: every route has `files` (without a block of its own) and is chosen by its
path, and the settings are among `root`, `index`, `media_type`, `default_media_type`,
`max_body`, `read_timeout`, `log`, `tls`, `http2`, `http3`, `http3_retry`,
`http3_early_data` and `http3_congestion`. Any other setting, a `when` route,
and a request with a range, a condition (`If-None-Match` and the like) or an upgrade take
the usual way, with the same reply. For a larger file only the head of the reply is kept: the
file is still looked up and opened for every request, and one whose size or modification
time changed takes the usual way. Each worker thread keeps its own replies, so cores do
not wait for one another, and up to 32 MiB of them are kept per port.
Over HTTP/2 and HTTP/3 the same sites keep replies for files of up to 64 KB, by the same
rules. Such a reply is sent by the task that serves the connection, with no task of its own
for the request.
`allium_ready_replies_total` counts the requests answered so.

`try` lists paths to test in order; the first that names an existing file (or,
ending in `/`, a directory with an index) is served. The last entry is not
tested: the request is routed again to it, as with nginx's `try_files`, so
`try {path}, /index.php?{query}` hands every other path to the route that runs
PHP. A last entry without `?` drops the query. `=404` (or any status) as the
last entry ends the list with that status instead. `try {path}, {path}/,
/index.html` is the usual fallback for a single-page app. Routes inherit
`try` from their site; `try off` turns it off in one.

## HTTPS and HTTP/2

A site gets HTTPS by the rules in [config.md](config.md#sites-and-automatic-https).
Its certificate comes from one of two places:

- `tls CERT KEY` (or `cert` and `key` in a `tls` block) reads PEM files: a
  chain with the server's certificate first, and an ECDSA P-256 or RSA key.
- Otherwise Allium gets a certificate itself through ACME (automatic HTTPS):
  see [automatic-https.md](automatic-https.md).

Every site on one port shares its listener, and each connection gets the
certificate for the name the client asks for (SNI); ECDSA and RSA
certificates for the same names serve clients of both kinds. TLS 1.3 is
always on, and TLS 1.2 (ECDHE with AEAD ciphers only) is offered too, as
nginx and Caddy do, so older clients can connect. `protocols tls1.3` in a
`tls` block turns TLS 1.2 off; since every site on a port shares its
listener, TLS 1.2 stays on while any site on the port keeps it. Sessions
resume from tickets.

`ciphers` in a `tls` block lists the cipher suites the port accepts, in
Allium's order of preference: the client gets the first one listed that it
also offers, whatever its own order, and a client that offers none of them
is refused.

```
example.com
    tls
        ciphers TLS_AES_256_GCM_SHA384, TLS_AES_128_GCM_SHA256, ECDHE-ECDSA-AES256-GCM-SHA384, ECDHE-RSA-AES256-GCM-SHA384
```

The names are the IANA names (`TLS_AES_128_GCM_SHA256`,
`TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256`) or, for TLS 1.2, the OpenSSL names
(`ECDHE-RSA-AES128-GCM-SHA256`). Allium has the three TLS 1.3 suites and the
six ECDHE suites with AES-GCM or ChaCha20-Poly1305 for TLS 1.2; `allium check`
refuses any other name. A list with no suite of one version leaves that
version's suites as they are, so a list of TLS 1.2 suites keeps TLS 1.3 at
its defaults. The suite is chosen before the client names the site, so
`ciphers` applies to a whole port like `client_ca`, and changing it takes a
restart.

`client_ca FILE` in a `tls` block asks clients for a certificate signed by
one of the CAs in `FILE` (PEM), and refuses the handshake without one;
`client_ca FILE optional` lets clients without a certificate in, but still
refuses a bad one. `{tls_client_name}` is the common name of the
certificate, for headers sent to a backend or for logs. The certificate is
asked for when the connection opens, before the name of the site is known,
so `client_ca` applies to a whole port: every site on that port must ask the
same, and `allium run` refuses a file where they differ. Such a port gives
no session tickets, so each connection presents its certificate. Changing
`client_ca` needs a restart.

OCSP stapling is on: for a certificate whose chain names its issuer and an
OCSP responder (the Authority Information Access extension), Allium asks the
responder whether it is still good and sends the signed answer in the
handshake to clients that ask (`status_request`), so they need not ask the
CA themselves. Answers are fetched at start, every six hours, and when a
certificate changes; a failed fetch keeps the last good answer while it is
valid. `ocsp off` in a `tls` block turns it off for that certificate.
Let's Encrypt certificates have named no responder since 2025, so they are
served without one. Responders are reached over `http://`, as they are
published. A port that opens later, once its first automatic certificate
arrives, gets answers after a restart.

HTTP/2 is offered over TLS through ALPN, and clients that don't ask for it get
HTTP/1.1. `http2 off` in any site on a port stops offering it on that port.
On a plain port HTTP/2 is off unless a site there says `http2 on`; then a
client that opens with the HTTP/2 preface (h2c with prior knowledge, as
gRPC clients and `curl --http2-prior-knowledge` do) is served HTTP/2, and
every other client HTTP/1.1. A client may also ask with the
`Upgrade: h2c` handshake (RFC 7540 3.2, as `curl --http2` does on `http://`
URLs): it gets `101 Switching Protocols`, the answer to that request on
HTTP/2 stream 1, and the rest of the connection over HTTP/2. On a route
with `stream_requests on` the handshake is passed over and the request is
answered over HTTP/1.1, which RFC 7540 allows.

The streams of one HTTP/2 connection are answered side by side: each runs in
a task of its own, so a slow backend, a large upload or a long-lived
WebSocket on one stream does not hold up the others. Up to 100 streams of a
connection are in progress at once; the client is refused more (with
`REFUSED_STREAM`, which browsers retry) until one ends.

`hsts 365d` adds `Strict-Transport-Security` to HTTPS replies.

HTTP/3 is new and off by default. `http3 on` in a TLS site makes its port
also answer QUIC on the same UDP port, with the same certificates, and
adds `Alt-Svc: h3=":443"; ma=86400` to the replies sent over TCP so that
browsers try it:

```
example.com
    http3 on
    proxy -> 127.0.0.1:8080
```

Requests over HTTP/3 go through the same sites, routes and handlers as
the others. A request body is held only up to its route's `max_body`: past
it the client gets `413` at once and is asked to stop sending
(STOP_SENDING), and the handshake bytes a client may send are capped at
64 KiB per encryption level.

A port's connections are shared among several loops, one per worker thread
(at most 16), so HTTP/3 uses every core Allium has. One task reads the UDP
socket and hands each packet to the loop that has its connection. The
first byte of the connection ids Allium gives out names the loop, so a
client that changes its address stays with it. Each request is answered in
a task of its own, and its reply goes out as soon as it is ready; replies
that become ready together share packets. A loop reads no further while 64
of its requests wait to be started, so under heavy load packets wait
their turn, and are dropped once 1,024 wait for one loop, instead of
thousands of requests being half done.

What is built: the QUIC
handshake (TLS 1.3 inside QUIC), packet protection with every TLS 1.3
cipher suite, acknowledgements, loss detection and resending with NewReno
congestion control, flow control, and HTTP/3 requests and replies.

Request headers are decoded with a QPACK dynamic table of 4 KiB, so a
client can send a repeated header once and refer to it afterwards; a
request whose headers need table entries that are still on their way
waits for them (up to 16 such requests per connection). Replies are
encoded with QPACK's static table and plain literals.

Clients can move. A phone that switches from Wi-Fi to mobile data, or a
client behind a NAT that changes its port, keeps its connection: Allium
gives each client spare connection ids, follows its packets to the new
address, and checks the new path with a PATH_CHALLENGE before it sends
more than three times what arrived there. When the address itself changed
(not only the port), congestion control starts again for the new path.

Keys are renewed during a connection. When a client updates its 1-RTT
keys Allium follows, and Allium updates them itself after about four
million packets in one key phase, well within AES-GCM's limit (RFC 9001
6.6).

Retry protects the handshake from spoofed addresses. While more than 64
handshakes are pending on a port, as under a flood of Initial packets
with forged source addresses, each new client first gets a Retry with a
token, and Allium does no work for it until the client comes back with
the token from the same address. `http3_retry on` does this for every new
client, at the cost of one more round trip:

```
example.com
    http3 on
    http3_retry on
```

Datagrams start at 1,200 bytes, the size every QUIC path must carry.
Once the handshake is done Allium sends one padded probe of 1,452 bytes
(what fits a 1,500-byte Ethernet MTU); when the client acknowledges it,
the rest of the connection uses datagrams that large, which means fewer
packets for the same reply. A lost probe is tried at most three times and
never counts as congestion (RFC 8899). A client that moves to a new
address starts again at 1,200.

After the handshake Allium paces what it sends (RFC 9002 7.7): about the
congestion window per round trip, twice that while the window is still
growing and 1.25 times it after, instead of a whole window in one burst.
A burst is at most 5 ms worth at that rate, and never less than ten
datagrams. Pacing keeps a link with a short queue, such as a home router,
from dropping the end of each burst, which the sender would then take for
congestion.
When no acknowledgement comes in time (a probe timeout), Allium sends
again what its two oldest unacknowledged packets carried, past the
congestion window, rather than everything in flight; the rest waits for an
acknowledgement or for loss detection.

Congestion control is NewReno (RFC 9002 7) unless a site asks for BBR:

```
example.com
    http3 on
    http3_congestion bbr
```

NewReno halves its window on each loss, so a path that drops packets for
reasons other than congestion, such as a weak wireless link, slows it down
a lot: at 1% loss and a 50 ms round trip it moves about 2.5 Mbit/s. BBR
(version 1) instead measures the path's bandwidth and shortest round trip,
sends at that rate and keeps about two bandwidth-delay products in flight,
so random loss costs it little. Its startup, which doubles the rate each
round trip, stops once the bandwidth stops growing or a round trip loses
more than 2% of what it sent. Its window also leaves room for
acknowledgements that arrive in bursts, as they do from a busy or
delay-acknowledging client, so a short round trip doesn't leave it waiting
on its own window. In exchange it can fill a short queue that
NewReno would leave room in. The setting applies to every HTTP/3
connection on the site's port.

An HTTP/3 reply is read as the client takes it: Allium reads a file, or a
backend's reply, 64 KiB at a time, and only while less than 256 KiB of the
reply waits to be sent. A large download holds about that much memory, not
the whole file, and a backend that answers faster than the client reads is
slowed to the client's pace. When the client cancels the request or goes
away, Allium stops reading.

Clients that come back resume their TLS session. After each handshake
Allium gives the client a session ticket (valid for two hours, sealed with
a key that never leaves the process), so the next connection
skips the certificate and key exchange. With `http3_early_data on`, the
ticket also lets the client send its first requests in 0-RTT, together
with its first handshake packet, which saves a whole round trip:

```
example.com
    http3 on
    http3_early_data on
```

Early data has a cost: an attacker who records a client's first flight
can send it again (RFC 8446 8). Allium limits what a replay can do in
three ways:

- Each ticket is good for early data once. A second connection with the
  same ticket gets a normal handshake, and its requests wait for it.
- Only `GET`, `HEAD` and `OPTIONS` requests are answered straight from
  early data. Any other request that arrives in 0-RTT waits until the
  handshake is done, which a replayed flight never reaches.
- A request answered early is proxied with `Early-Data: 1` (RFC 8470), so
  a backend can refuse it with `425 Too Early`. Allium then waits for the
  handshake and asks the backend again, instead of passing the 425 on.

Replies to early requests go out at once, before the handshake is done,
within the three-times limit that applies until the client's address is
proved. Early data is off by default, and nginx's `ssl_early_data on`
imports to it. Allium takes early data over QUIC only, never over TLS on
TCP, and a port with `client_ca` gives no tickets, so it has none.

When Allium stops, each HTTP/3 connection gets a GOAWAY: the requests it
already sent are answered, then the connection closes, and the server
waits for this within its `grace` period, as it does for HTTP/1.1 and
HTTP/2. A client that sends packets for a connection Allium no longer has
(after an idle timeout, for instance) gets a stateless reset at once
instead of waiting for its own timeout (RFC 9000 10.3; at most 100 a
second). The idle timeout is 30 seconds, or the client's own when it
asks for less.

WebSockets over HTTP/3 (RFC 9220) are proxied as
[proxy.md](proxy.md#over-http2-and-http3) describes. The same QUIC code
also runs as a client, for backends that speak HTTP/3
([proxy.md](proxy.md#http3-backends)). The packet
protection is checked against RFC 9001's test vectors, Retry against its
Retry example, and QPACK against RFC 9204's examples; `tests/h3/run.sh`
tests the server against aioquic, a full HTTP/3 client, including key
updates, a client that moves twice, Retry, 0-RTT with a replayed ticket,
and a request still running when the server stops.

## Compression

```
compress gzip, br, zstd
    min_size 1kb
    types text/html, application/json
```

`compress` lists the algorithms in the order Allium prefers them; each reply
uses the first one the client's `Accept-Encoding` accepts. A reply is
compressed when it is a `200` with a compressible type (text, JSON,
JavaScript, XML, SVG, WebAssembly and the like, or exactly `types` when
given), at least `min_size` (512 bytes by default), and not already encoded.
Compressed replies carry `Vary: Accept-Encoding` and a weak `ETag`. Files over
16 MiB are not compressed on the fly; use `precompressed on` for those.

A static file is compressed once per algorithm and level, and the result is
kept with the [open-file cache](#the-open-file-cache) for as long as the
file's size and modification time stay the same. The next request for it is
answered from memory, with no compression work. Up to 64 MiB of compressed
files are kept, each up to 4 MiB, and `file_cache off` turns this off too.
Proxied and generated replies are compressed again for every request.
A reply whose length isn't known in advance (a streamed proxy reply, over
64 KiB or chunked) can only be gzipped: each piece is compressed as it
passes, so the client gets the start of the body before the backend sends
the end. When the client doesn't accept gzip, or `compress` doesn't list it,
such a reply is passed through as it is.

## Access logs

```
global
    log /var/log/allium/access.log

api.example.com
    log /var/log/allium/api.log format json
    /health
        log off
```

`log` names a file, `stdout`, `stderr` or `off`, then either `format` with
`combined` (the default, as nginx's), `common` or `json`, or
`template "..."` with the placeholders of
[config.md](config.md#placeholders) and these, which only log templates have:

| Placeholder | Is |
|---|---|
| `{status}`, `{bytes_sent}`, `{request_line}` | the reply's status, the bytes of its body, and the request line (`GET /a HTTP/1.1`) |
| `{time}`, `{time_iso}`, `{time_ms}` | when the line is written: `10/Oct/2026:13:55:36 +0000`, ISO 8601, or Unix milliseconds |
| `{duration}`, `{duration_s}` | how long the request took, in milliseconds, or in seconds with three decimals as nginx's `$request_time` |
| `{upstream}`, `{upstream_status}` | the backend that answered and its status |
| `{upstream_duration}`, `{upstream_duration_s}` | the backend's time, in milliseconds or seconds: from connecting until its reply head arrived, and its body when Allium reads it whole |
| `{upstream_header.NAME}` | a header the backend sent, before `header_down` changes it |
| `{response_header.NAME}` | a header of the reply as sent to the client |

The backend placeholders are `-` when no backend answered, as are header
placeholders for a header the reply doesn't have. A site or route's `log`
replaces the global one; with none set, nothing is logged. Times are in UTC.

```
global
    log /var/log/allium/access.log template "{remote_ip} [{time}] \"{request_line}\" {status} {duration_s} {upstream_status} {upstream_duration_s} \"{upstream_header.X-User}\""
```

Each log file has a writer task of its own: requests hand it their line and
move on, and it writes in batches. A JSON line looks like this:

```json
{"time":"2026-12-04T08:12:05.721Z","remote_ip":"127.0.0.1","host":"example.com","method":"GET","uri":"/","protocol":"HTTP/2","status":200,"bytes":22,"duration_ms":0.41,"tls":true,"referer":"","user_agent":"curl/8.5.0"}
```

Some handlers add fields of their own: `mcp_method`, `mcp_tool` and
`mcp_denied` for the MCP gateway, and `tokens_in` and `tokens_out` on routes
with token quotas ([ai.md](ai.md)).

Files roll over on their own, with no `logrotate` needed:

```
global
    log /var/log/allium/access.log roll 100mb every 1d keep 7
```

When the file reaches `roll` or is `every` old, `access.log` becomes
`access.log.1`, the older files move up one, and those past `keep` (5 unless
set) are removed. The first `log` line that names a file sets its roll-over.

## Error log

```
global
    error_log /var/log/allium/error.log level warn
```

Allium's own messages, each starting `allium:`, go to standard error unless
`error_log` names a file (added to, created if missing) or `off`. They are of
two kinds: notes about what Allium is doing (serving, reloaded, stopping), at
`info`, and problems (a backend that fails, a certificate that can't be
renewed, a refused reload), at `warn`. `debug` and `info`, the default, write
both; `warn` and `error` write only problems.

A reload (`SIGHUP`, `allium reload` or a saved file with `watch on`) opens the
file again, so a log rotated by renaming it carries on in a new file:

```
mv /var/log/allium/error.log /var/log/allium/error.log.1
kill -HUP $(pidof allium)
```

Changing `error_log` to another file takes effect at the next reload. Going
from a file back to `stderr` takes a restart, since standard error is then
the file itself; Allium says so and keeps writing to the file. The file is
opened before `user` gives root up, so it may live where only root can write;
a reload after that opens it as the new user.

## Metrics

```
global
    metrics 127.0.0.1:9180
```

`metrics ADDRESS` opens a listener of its own that answers `GET /metrics` in
the Prometheus text format. Keep it on a private address: it is not
authenticated, and it names every site and backend.

| Metric | Type | Labels |
|---|---|---|
| `allium_requests_total` | counter | `site`, `code` |
| `allium_request_duration_seconds` | histogram | `site` |
| `allium_response_bytes_total` | counter | `site` |
| `allium_requests_in_flight` | gauge | |
| `allium_ready_replies_total` | counter | static files and cache hits answered with a kept reply or a kept head |
| `allium_upstream_up` | gauge | `backend`: 0 while it is marked down or failing health checks |
| `allium_upstream_active_requests` | gauge | `backend` |
| `allium_upstream_failures` | gauge | `backend`: failures in a row |
| `allium_reloads_total` | counter | |
| `allium_build_info` | gauge | `version`, `ail` |
| `allium_start_time_seconds` | gauge | |

`site` is the site's first address as written, or `-` for requests no site
answered. The `allium_upstream_*` series list every backend of the
configuration's `proxy` lines from the start, and a backend found later
(`discover`) once it has had a request. The duration runs from the request head to the last byte of the
reply. Counters are kept across reloads.

## Tracing

`tracing URL [sample F]` in the global block sends an OpenTelemetry span for
each request to the collector at `URL`, over OTLP/HTTP with the JSON
encoding (to `URL/v1/traces`), in batches every two seconds:

```
global
    tracing http://otel-collector:4318 sample 0.1
```

- A request with a W3C `traceparent` header continues the caller's trace,
  and the caller's sampled flag decides whether the span is sent. Any other
  request starts a trace, sent with probability `sample` (1, every request,
  by default).
- Backends get a `traceparent` that names Allium's span, so their spans
  join the same trace.
- Each span is named after the method and carries the semantic-convention
  attributes: method, path, query, scheme, host, port, client address,
  protocol version, status, body size and user agent, plus `allium.site`.
  Replies of 500 and above mark the span as an error.
- If the collector falls behind, spans beyond 8,192 waiting are dropped
  rather than slowing requests.

## Limits and timeouts

| Setting | Default | What happens when it is passed |
|---|---|---|
| request head | 32 KiB, 100 header fields | `431` |
| request line | 8 KiB | `414` |
| `max_body` | 1 MiB | `413` |
| HTTP/2 and HTTP/3 fields | the request-head limits, counted as the fields would take in HTTP/1.1; a compressed field section that decodes to over 64 KiB ends the connection | `431` |
| HTTP/2 and HTTP/3 bodies | 16 MiB, whatever `max_body` allows | `413` |
| `header_timeout` | 60 s | the connection closes |
| `idle_timeout` | 75 s between requests on a keep-alive connection | the connection closes |
| `grace` | 10 s for requests in flight at a stop | Allium exits anyway |
| `max_connections` (global) | no limit | new client connections are closed at once until one ends |
| `max_connections N per_ip M` (global) | no limit | the same for one client address with `M` open (the connection's own address, so not behind a load balancer) |
| `backlog` (global) | 511 new connections waiting per port | the system refuses or drops new connections until Allium accepts some |

`reuse_port on` in the global block opens every site port with
`SO_REUSEPORT`, so several Allium processes (or an old and a new one) can
listen on the same port; on Linux the kernel spreads new connections over
them. It is refused on Windows.

Request bodies are read in full (up to `max_body`) before the handler runs.

## Strict HTTP/1.1

Requests are parsed strictly (RFC 9112), so a request can't mean one thing to
Allium and another to a backend behind it. These get `400`: `Content-Length`
together with `Transfer-Encoding`; two different `Content-Length` values, or
one that is not plain digits; a `Transfer-Encoding` that does not end in
`chunked`, or names it twice; `Transfer-Encoding` in HTTP/1.0; whitespace
before a header's colon; obsolete line folding; a bare CR; a control
character in a header; a missing or repeated `Host` in HTTP/1.1. Other
transfer codings get `501`, other HTTP versions `505`, and an `Expect` other
than `100-continue` gets `417`. A line may end in CRLF or a bare LF.

## Concurrency

Every connection is served by a plain AIL task with straight-line code (v1
spec, section 5.1). AIL runs tasks on a pool of operating-system threads,
and a task that waits on the network parks: it gives its thread back until
the socket is ready
([kksimp/ail#2224](https://github.com/kksimp/ail/issues/2224)). An idle
keep-alive connection or a slow client therefore costs a small stack, not a
thread, and the number of open connections is not bounded by the pool.

On Windows, AIL parks tasks only when the environment sets `AIL_PARK=1`
([kksimp/ail#2423](https://github.com/kksimp/ail/issues/2423)), and only
while they wait to read from a socket or to accept a connection; a task
waiting to write keeps its thread. `allium run` sets `AIL_PARK=1` for itself
when the variable is not set, so Windows serves like Linux and macOS.
Setting `AIL_PARK=0` turns parking off on any system, to compare; Allium
then waits in `accept` with one task per listener on Windows instead of
four, so that the listeners alone cannot use up the pool.

`allium run` also gives AIL's collector a heap goal of 128 MB: it collects
after about 128 MB of new allocation, not after a few times the live data.
A server's live data is small, so the default goal made it collect often.
With the larger goal a static keep-alive request needs about 8% less CPU,
and the server's memory grows by about 115 MB (28 MB to 143 MB in that
test). Set `AIL_GC_GOAL_MB` in the environment to choose another goal; Allium
then leaves the setting to AIL (AIL rule mem.gc.9).

The goal is not a limit: Allium sets no memory limit of its own. If you set
one with `AIL_MAX_MEMORY_MB`, give it at least twice the memory the server
normally uses. Closer to that, a large allocation can fail although enough
memory is free in total, because no free piece is long enough, and the
server then stops
([kksimp/ail#3658](https://github.com/kksimp/ail/issues/3658)).

`workers` in the global block sets the size of that pool: a number from 1
to 64, or `auto` for every core the machine has (slower efficiency cores
included). Without it the pool is the cores the process may use (the fast
ones, on a Mac). A reload applies a new value.
