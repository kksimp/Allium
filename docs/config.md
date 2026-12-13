# Configuring Allium

Allium reads one file, `allium.conf`, written in a small format of its own:
indentation for nesting, one setting per line, and nothing to quote unless a
value has spaces in it. This page explains the format from the top down, then
lists every setting.

```
# allium.conf
example.com, www.example.com
    root /srv/site
    files
    redirect www.example.com -> example.com

api.example.com
    proxy /v1/* -> app1:8080, app2:8080
        balance least-conn
        health /healthz every 10s
    limit 100/min per ip

:8080
    tls off
    files /var/www
```

That file serves a static site over HTTPS with a certificate Allium gets by
itself, sends `www.` visitors to the bare domain, balances an API across two
backends, rate-limits it, and serves a second directory on port 8080 over
plain HTTP.

`allium check` reads a file and reports every problem in it; `allium fmt`
rewrites it in the standard layout; `allium import` converts an nginx
configuration ([nginx-import.md](nginx-import.md)).

## The shape of a file

A file is a list of **blocks**. A block starts on a line at the left margin,
and everything indented under it belongs to it.

| Block | Starts with | Holds |
|---|---|---|
| Site | one or more addresses: `example.com, www.example.com` | settings and routes for those addresses |
| `global` | `global` | server-wide settings: the admin listener, ACME email, logs, workers |
| `upstream NAME` | `upstream backend` | a named group of backends, used as `proxy -> backend` |
| `chain NAME` | `chain secure` | a named list of middleware, applied with `use secure` |
| `stream ADDRESS` | `stream :6432` | a TCP (or TLS-terminating) proxy |
| `include` | `include sites/*.conf` | the blocks of other files, read in place of this line |

Inside a block, each line is a **setting**: a name, then its values.

```
max_body 10mb
proxy -> app:8080
limit 100/min per ip burst 20
```

Some settings have a block of their own for their options, indented under
them:

```
proxy -> app1:8080, app2:8080
    balance least-conn
    health /healthz every 10s
```

### Comments, blank lines and long lines

`#` starts a comment, either on a line of its own or after a setting. Blank
lines are ignored. A line that ends with a comma continues on the next line,
so a long list can be written one item per line:

```
proxy -> 10.0.0.11:8080,
    10.0.0.12:8080,
    10.0.0.13:8080
```

Indent with spaces; a tab in the indentation is an error. Any consistent
indentation works, and `allium fmt` rewrites it to four spaces per level.

## Sites and automatic HTTPS

A site's first line lists the addresses it answers on, separated by commas. An
address is a host name, a port, or both, and decides whether the site gets
HTTPS:

| Written | Listens on | HTTPS |
|---|---|---|
| `example.com` | 443, and 80 for a redirect to HTTPS | yes, with a certificate Allium gets and renews |
| `example.com:8443` | 8443 | yes |
| `*.example.com` | 443, and 80 for a redirect | yes (needs `dns` or `on_demand` in a `tls` block) |
| `https://example.com` | 443 only | yes |
| `http://example.com`, `example.com:80` | 80 | no |
| `:8080` | 8080, for any host | no |
| `localhost`, `127.0.0.1`, a name with no dot | 80 | no |

A domain gets HTTPS because it can get a public certificate; a bare port, an
IP address or `localhost` cannot, so they stay plain HTTP. A site's `tls`
setting overrides this for its addresses:

- `tls off` turns HTTPS off.
- `tls on` (automatic certificates), `tls internal` (a local certificate
  authority, for development) or `tls CERT KEY` (your own files) turn it on for
  every address not written with `http://` or port 80.
- `https://localhost` or `https://127.0.0.1` turns it on for that address; its
  certificate comes from the local CA (see
  [Automatic HTTPS](automatic-https.md#the-local-ca-tls-internal)).
- A `tls` block sets the details: protocol versions, ciphers, client
  certificates, OCSP stapling and the ACME DNS provider.

Two sites can't share a host and port; a site with only a port answers every
host that no other site on that port names.

## Routes

Inside a site, a line that starts with a path or a pattern begins a **route**:
a block of settings for the requests it matches.

```
example.com
    root /srv/site
    files

    /api/*
        proxy -> 127.0.0.1:9000

    /login
        limit 5/min per ip

    ~* \.(png|jpg|webp)$
        expires 30d
```

| Matcher | Matches |
|---|---|
| `/login` | exactly `/login` |
| `/api/*` | every path that starts with `/api/` |
| `/api*` | every path that starts with `/api` (`/api`, `/apis`, `/api/x`) |
| `~ REGEX` | paths the regular expression matches (RE2 syntax) |
| `~* REGEX` | the same, ignoring case |
| `when CONDITION and ...` | requests for which every condition holds |
| `@NAME` | no request path; the last entry of `try` sends requests to it |

`*` may only end a path; anything more complex is a pattern. One route can
list several matchers, separated by commas: `/api/*, /graphql`.

### Named routes

A **named route**, `@app`, is reached only through `try`: when none of the
other entries names a file, the request goes to the named route unchanged,
with its path and query as the client sent them. It is the usual way to serve
an application's static files directly and pass everything else to the
application:

```
example.com
    root /srv/app/public
    try {path}, @app
    files

    @app
        proxy -> 127.0.0.1:3000
```

A named route sits directly in a site, has one name of letters, digits, `-`
and `_`, and holds no routes of its own. It inherits the site's settings like
any route. `allium check` reports a `try` that names a route the site doesn't
have, and a name anywhere but last in `try`. nginx's named locations
(`location @app`) convert to named routes. A backend's `X-Accel-Redirect` can
name one too ([proxy.md](proxy.md#x-accel-redirect)).

A route with `internal on` is like a named route reached by path: it answers
only requests that `try`, an index file or a backend's `X-Accel-Redirect`
routed to it, and a client's own request gets `404`. Routes inside it inherit
the setting unless they say `internal off`.

### Which route wins

Order in the file never changes which route handles a request. At each level,
Allium checks, in this order:

1. `when` routes, those with more conditions first;
2. an exact path;
3. the longest matching prefix;
4. patterns, longest pattern first.

Two `when` routes at the same level with the same number of conditions must be
unable to match the same request, for example `when header X-Beta = 1` and
`when header X-Beta = 2`; otherwise `allium check` reports them. Routes nest,
and a nested route refines its parent: inside `/api/*`, the route
`/api/admin/*` handles the admin paths and the parent handles the rest.

### `when` conditions

```
when header X-Beta = 1
when header Authorization
when method POST, PUT
when query debug = 1 and ip 10.0.0.0/8
when protocol h3
```

| Condition | Tests |
|---|---|
| `header NAME [= VALUE, ...]` | a request header is present, or has one of the values |
| `query NAME [= VALUE, ...]` | a query parameter |
| `cookie NAME [= VALUE, ...]` | a cookie |
| `method METHOD, ...` | the HTTP method |
| `ip RANGE, ...` | the client address, such as `10.0.0.0/8` |
| `protocol PROTOCOL, ...` | `http`, `https`, `h1`, `h2` or `h3` |
| `host HOST, ...` | the request's host |

### Inheritance and handlers

A route starts with every setting of its site (or parent route) and replaces
the ones it sets itself. A **handler** is the setting that produces the
response: `proxy`, `files`, `fastcgi`, `respond`, `mcp`, or a `redirect` with
no `from`. A site or route has at most one handler; a route without one uses
its parent's. Everything else is **middleware**, applied in the order the
request passes through: access rules, authentication, rate limits, rewrites,
headers, compression and caching.

A `proxy`, `fastcgi` or `mcp` line that names a path is a short way to write a
route holding it. These two are the same:

```
proxy /v1/* -> app:8080
```

```
/v1/*
    proxy -> app:8080
```

## Values

| Kind | Written as | Examples |
|---|---|---|
| Word | anything without spaces or commas | `/srv/site`, `least-conn`, `X-Frame-Options` |
| String | double quotes, with `\"`, `\\`, `\n`, `\t`, `\r` | `"public, max-age=60"` |
| Number | digits | `16`, `3` |
| Duration | a number and a unit: `ms`, `s`, `m`, `h`, `d`, `w`; parts add up | `500ms`, `10s`, `1h30m`, `30d` |
| Size | a number and a unit: `b`, `kb`, `mb`, `gb`, `tb`, each 1024 times the last | `512b`, `64kb`, `10mb` |
| Rate | a count, `/`, and `s`, `min`, `hour` or `day` | `10/s`, `100/min`, `5000/day` |
| Switch | `on` or `off` | `browse on` |
| Status | an HTTP status code | `301`, `404` |
| Target | `host:port`, `:port`, `SCHEME://host[:port][/path]`, `unix:/path`, or an upstream's name | `app:8080`, `https://api.example.com`, `unix:/run/php.sock`, `backend` |
| List | values separated by commas | `gzip, br`, `app1:8080, app2:8080` |

Units are lower case; `10MB` is an error with a hint. A target's scheme is
`http`, `https`, `h2c`, `grpc`, `grpcs`, `h3`, `ws` or `wss`, and a host name with no
port needs one (`app.internal:80`) or a scheme (`http://app.internal`), so a
typo can't silently become an upstream name.

### Placeholders

Values that build text from the request, such as `try`, `redirect`, `header`,
`header_up` and log templates, take placeholders in braces:

```
redirect -> https://example.com{uri} 301
try {path}, {path}/, /index.html
header_up X-Real-IP {remote_ip}
```

| Placeholder | Is |
|---|---|
| `{host}` | the request's host |
| `{uri}` | the path and query as the client sent them |
| `{path}` | the path |
| `{query}`, `{query_suffix}` | the query; the same with its `?`, or nothing |
| `{scheme}`, `{method}`, `{protocol}` | `http` or `https`; the method; `HTTP/1.1`, `HTTP/2` or `HTTP/3` |
| `{remote_ip}`, `{remote_port}`, `{remote_user}` | the client's address, port and authenticated user |
| `{country}` | the client's ISO country code from the `geoip` database, or empty |
| `{server_port}` | the port the request arrived on |
| `{tls_client_name}` | the common name of the client's certificate, on a port with `client_ca` |
| `{forwarded_for}` | the client's `X-Forwarded-For` with its address added |
| `{request_id}` | a unique ID for the request |
| `{header.NAME}`, `{cookie.NAME}`, `{arg.NAME}` | a request header, cookie or query parameter |
| `{1}` to `{9}` | the groups captured by a route's or rewrite's pattern |
| `{root}` | the `root` directory |
| `{tls_version}` | the TLS version, or empty over plain HTTP |
| `{status}`, `{duration}`, `{upstream_status}`, `{upstream_header.NAME}`, `{response_header.NAME}` and the like | in log templates only; see [access logs](serving.md#access-logs) |

Write `{{` and `}}` for literal braces in these values.

### Environment variables

`env.NAME` in place of a value is the environment variable `NAME`, read when
the file is loaded. An unset variable is an error, so a missing secret never
becomes an empty one:

```
api.example.com
    auth keys env.API_KEYS_FILE
    proxy -> env.APP_ADDRESS
```

### Includes

`include PATTERN` reads other files in its place, at any level: at the top for
whole sites, inside a site for shared settings. Paths are relative to the file
that includes them; a pattern with `*` or `?` may match no files, a plain path
must exist. Each file is included once, and includes nest at most 16 deep.

```
include sites/*.conf
```

## Upstreams, chains and streams

An **upstream** names a group of backends with their balancing and health
settings:

```
upstream backend
    server 10.0.0.11:8080 weight 2
    server 10.0.0.12:8080
    server 10.0.0.13:8080 backup
    balance least-conn
    health /healthz every 5s

app.example.com
    proxy -> backend
```

For backends with no options, the short form fits on one line:
`upstream backend -> 10.0.0.11:8080, 10.0.0.12:8080`.

A **chain** names middleware to apply in several places:

```
chain secure
    header X-Frame-Options DENY
    header X-Content-Type-Options nosniff
    limit 10/s per ip burst 20

example.com
    use secure
    files
```

A chain may `use` other chains, but not itself.

A **stream** proxies TCP connections, optionally terminating TLS:

```
stream :6432
    tls /etc/ssl/db.pem /etc/ssl/db.key
    proxy -> 10.0.1.5:5432
        connect_timeout 3s
    idle_timeout 10m
```

## Errors

`allium check` reads the whole file and reports every problem it finds, in
line order, each with its file, line and column. Where a fix is likely, the
message suggests it, and a `hint:` line under it shows how the setting is
written:

```
allium.conf:3:9: unknown setting "balence"; did you mean "balance"?
allium.conf:7:5: "balance" can't be used in a site
    hint: it belongs in a proxy block, an upstream block or an mcp block
allium.conf:9:11: "fortnight" is not a rate period; use s, min, hour or day
    hint: limit RATE per ip|key|host|user [burst NUMBER] [nodelay] [status STATUS]  or  limit RATE per header NAME [burst NUMBER] [nodelay] [status STATUS]
```

Nothing is guessed. An unknown name, a setting in the wrong block, a value of
the wrong kind, a setting given twice, two handlers in one block, two sites on
the same address, a reference to an upstream or chain that doesn't exist, and
two `when` routes that could match the same request are all errors. `allium
check` stops after 50 problems.

## Formatting

`allium fmt FILE` rewrites a file in the standard layout: four spaces per
level, one space between values, `a, b` for lists, at most one blank line in a
row, and one blank line between top-level blocks. Comments stay where they
are. `allium fmt --check FILE` changes nothing and names the files that need
formatting. Formatting only needs the file's syntax to be valid, so it works
on a file that `allium check` would reject.

## The JSON model

Every source of configuration, whether this file, the admin API or a provider
such as Docker or Kubernetes, produces the same structured model: global
settings, sites (addresses, settings and routes), upstreams, chains and
streams, with each value typed (durations in milliseconds, sizes in bytes)
and each item carrying the file, line and column it came from. The admin API
serves and accepts this model as JSON (milestone M7).

## Grammar

The syntax, before settings are given their meaning:

```ebnf
file        = { line } ;
line        = blank | comment | entry ;
entry       = indent token { token } [ comment ] newline { continued } ;
continued   = (* an entry whose last token is "," continues on the next line *)
              indent token { token } [ comment ] newline ;
indent      = { " " } ;                    (* the same for siblings, deeper for children *)
token       = word | string | "," | "->" ;
word        = char { char } ;              (* no space, tab, ",", or leading "#" or '"' *)
string      = '"' { char | escape } '"' ;
escape      = "\" ( '"' | "\" | "n" | "t" | "r" ) ;
comment     = "#" { any } ;                (* at the start of a line, or after a space *)
```

And the structure the entries form:

```ebnf
config      = { top } ;
top         = site | global | upstream | chain | stream | include ;
site        = address { "," address } block ;
global      = "global" block ;
upstream    = "upstream" name ( block | "->" target { "," target } ) ;
chain       = "chain" name block ;
stream      = "stream" address { "," address } block ;
include     = "include" pattern { pattern } ;
block       = INDENT { setting | route | include } DEDENT ;
route       = matcher { "," matcher } block
            | "when" condition { "and" condition } block ;
matcher     = path | "~" regex | "~*" regex | "@" name ;
setting     = name { value } [ block ] ;   (* each setting's values are in the tables below *)
```

## Settings

Each table lists what a setting takes, written in a short form: `UPPER CASE`
is a value of that kind, `a|b` is one of these, `[...]` is optional, and
`...` means one or more, separated by commas. Optional keywords such as
`[every DURATION]` may come in any order after the rest. A setting may appear
once in a block unless it adds to a list (`header`, `limit`, `redirect`,
`allow`, `deny`, `use` and the like).

<!-- settings:start (generated by tools/gen-docs.sh) -->
### Global and server-wide

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `admin` | `admin ADDRESS\|off [token_file PATH]` | the global block | Where the admin API listens (off by default); a public address needs a bearer token file. |
| `file_cache` | `file_cache on\|off [max NUMBER] [valid DURATION]` | the global block | The open-file cache of static files: link checks, missing paths and small files (up to 64 KiB) kept whole, on by default, up to max entries (16384), each trusted for valid (1s); it also keeps static files compressed on the fly. |
| `geoip` | `geoip PATH` | the global block | A MaxMind DB country (or city) database, for allow_countries, deny_countries and {country}. |
| `trusted_proxies` | `trusted_proxies FROM...` | the global block | Believe these proxies (load balancers, CDNs) about the client's address. |
| `client_ip_header` | `client_ip_header NAME` | the global block | The header trusted proxies name the client in: X-Forwarded-For by default, or Forwarded (RFC 7239). |
| `bind` | `bind HOST` | the global block | The local address every port listens on; all IPv4 addresses (0.0.0.0) by default. |
| `email` | `email VALUE` | the global block, a tls block | The contact address for ACME certificate accounts. |
| `acme_ca` | `acme_ca URL` | the global block, a tls block | The ACME directory URL; Let's Encrypt by default. |
| `storage` | `storage redis\|consul\|etcd ENDPOINT [prefix VALUE]`<br>`storage PATH` | the global block | The directory for certificates, ACME state and config history; or a Redis, Consul or etcd store that a cluster shares certificates through. |
| `workers` | `workers NUMBER\|auto` | the global block | How many worker threads; auto uses every core. |
| `user` | `user NAME [GROUP]` | the global block | The user (and group) to run as after binding ports (Unix). |
| `error_log` | `error_log off\|PATH [level debug\|info\|warn\|error]` | the global block | Where errors are logged, and the lowest level written. |
| `metrics` | `metrics ADDRESS\|off` | the global block | Where the Prometheus metrics endpoint listens. |
| `tracing` | `tracing URL [sample DECIMAL]` | the global block | Send OpenTelemetry traces to this OTLP/HTTP endpoint. |
| `provider` | `provider docker\|kubernetes\|consul\|etcd\|redis\|http [ENDPOINT] [key VALUE] [every DURATION]`<br>`provider plugin NAME [ENDPOINT] [every DURATION]` | the global block | A dynamic configuration source: sites from a URL (http), a key in Consul, etcd or Redis, Docker container labels, or Kubernetes Ingresses, read every 10s (or every); plugin asks an extension's provider. Its block takes the tls_* settings. |
| `max_connections` | `max_connections NUMBER [per_ip NUMBER]` | the global block, a stream block | The most client connections open at once, in all and (global only) from one address. |
| `history` | `history NUMBER` | the global block | How many earlier configurations the admin API keeps for rollback. |
| `watch` | `watch on\|off` | the global block | Reload when the configuration file or a file it includes changes (off by default). |
| `backlog` | `backlog NUMBER` | the global block | How many new connections each site port queues before Allium accepts them (511 by default). |
| `reuse_port` | `reuse_port on\|off` | the global block | Open site ports with SO_REUSEPORT, so several Allium processes can share them (Linux and macOS). |
| `grace` | `grace DURATION` | the global block | How long a reload or shutdown waits for requests in flight. |
| `read_timeout` | `read_timeout DURATION` | the global block, a site, a proxy block, an upstream block, an mcp block, a fastcgi, scgi or uwsgi block | How long to wait for the client's request body, or for a backend's response. |
| `write_timeout` | `write_timeout DURATION` | the global block, a site | How long a response may take to send. |
| `idle_timeout` | `idle_timeout DURATION` | the global block, a site, a stream block | How long an idle keep-alive connection stays open. |
| `header_timeout` | `header_timeout DURATION` | the global block, a site | How long a client may take to send its request headers. |
| `max_body` | `max_body SIZE` | the global block, a site, a route | The largest request body accepted (413 above it). |
| `log` | `log off\|PATH [format common\|combined\|json] [template VALUE] [roll SIZE] [every DURATION] [keep NUMBER]` | the global block, a site, a route | Where access logs go, their format, and when the file rolls over. |

### Sites, routes and chains

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `tls` | `tls off\|on\|internal`<br>`tls CERT KEY`<br>`tls` | a site, a stream block | HTTPS: off, automatic (on), a local CA (internal), or a certificate and key. |
| `http2` | `http2 on\|off` | a site | Whether HTTP/2 is offered (on by default with TLS). |
| `http3` | `http3 on\|off` | a site | Also answer HTTP/3 over QUIC on this TLS port's UDP port, and advertise it with Alt-Svc (off by default while it is new). |
| `http3_retry` | `http3_retry on\|off` | a site | Check every new HTTP/3 client's address with a QUIC Retry first (one more round trip); off, Retry is used only while many handshakes are pending. |
| `http3_early_data` | `http3_early_data on\|off` | a site | Take requests a resuming HTTP/3 client sends in 0-RTT, a round trip sooner: GET, HEAD and OPTIONS are answered at once, other methods once the handshake is done. |
| `http3_congestion` | `http3_congestion newreno\|bbr` | a site | HTTP/3's congestion control: newreno (the default) backs off on every loss; bbr paces at the bandwidth it measures, so random loss slows it less. |
| `hsts` | `hsts DURATION\|off` | a site | Send Strict-Transport-Security with this max-age. |
| `root` | `root PATH` | a site, a route, a fastcgi, scgi or uwsgi block | The directory files are served from. |
| `files` | `files [PATH]` | a site, a route | Serve static files from root (or the given directory). |
| `media_type` | `media_type EXTS... -> TYPE` | a site, a route | Serve files with these extensions as this media type, in place of the built-in one. |
| `default_media_type` | `default_media_type TYPE` | a site, a route | The media type of files whose extension isn't known (application/octet-stream by default). |
| `index` | `index NAMES...` | a site, a route, a files block, a fastcgi, scgi or uwsgi block | The files tried for a directory request. |
| `try` | `try PATHS...` | a site, a route | Try these paths in order and serve the first that exists; the last is routed again, =404 ends with a status, off turns it off. |
| `proxy` | `proxy [MATCH] -> TARGET...` | a site, a route, a stream block | Send requests to these backends. |
| `fastcgi` | `fastcgi [MATCH] -> TARGET` | a site, a route | Send requests to a FastCGI server such as PHP-FPM. |
| `scgi` | `scgi [MATCH] -> TARGET` | a site, a route | Send requests to an SCGI server. |
| `uwsgi` | `uwsgi [MATCH] -> TARGET` | a site, a route | Send requests to a uwsgi server such as uWSGI. |
| `mcp` | `mcp [MATCH] -> TARGET...` | a site, a route | Gateway to Model Context Protocol servers. |
| `respond` | `respond STATUS [BODY]` | a site, a route | Answer with this status and body. |
| `redirect` | `redirect [FROM] -> TO [STATUS]` | a site, a route, a chain block | Redirect (from a host or path) to a URL; 301 by default. |
| `maintenance` | `maintenance on\|off [retry DURATION]` | a site, a route, a chain block | Answer 503 instead of running the handler, with Retry-After when retry is set. |
| `replace` | `replace FROM TO` | a site, a route, a chain block | Replace this text in text replies (HTML, CSS, JavaScript, JSON, XML). |
| `rewrite` | `rewrite MATCH -> TO` | a site, a route, a chain block | Change the request path before routing goes on. |
| `errors` | `errors STATUS... -> PAGE [template]`<br>`errors off` | a site, a route | Serve this page for these error statuses; `template` fills in its placeholders; off turns off the pages a route would inherit. |
| `cache` | `cache [on\|off]` | a site, a route | Cache responses in memory (and on disk). |
| `expires` | `expires DURATION\|off` | a site, a route, a chain block | Set Cache-Control max-age (and Expires) on responses. |
| `header` | `header NAME [VALUE]` | a site, a route, a chain block | Set a response header, add another with +Name, or remove it with -Name. |
| `limit` | `limit RATE per ip\|key\|host\|user [burst NUMBER] [nodelay] [status STATUS]`<br>`limit RATE per header NAME [burst NUMBER] [nodelay] [status STATUS]` | a site, a route, a chain block | Rate-limit requests per client IP, API key, host, signed-in user or header value; refused with 429, or status. |
| `tokens` | `tokens RATE per key\|ip`<br>`tokens RATE per header NAME` | a site, a route, a chain block | Limit LLM tokens per API key, counted from responses. |
| `auth` | `auth basic\|keys FILE [realm VALUE] [header VALUE]`<br>`auth jwt KEY [issuer VALUE]`<br>`auth forward URL`<br>`auth oidc ISSUER client CLIENT secret SECRET [scope VALUE] [claim VALUE] [session DURATION] [callback VALUE] [logout VALUE]` | a site, a route, a chain block | Require authentication: basic users, API keys, JWT, a forward-auth service, or an OpenID Connect login. |
| `allow_countries` | `allow_countries CODES...` | a site, a route, a chain block | Allow only clients from these countries (ISO codes, by geoip); others get 403. |
| `deny_countries` | `deny_countries CODES...` | a site, a route, a chain block | Refuse clients from these countries (ISO codes, by geoip) with 403. |
| `allow` | `allow FROM...` | a site, a route, a chain block, a stream block | Allow these client addresses; once any allow is set, others get 403. |
| `deny` | `deny FROM...` | a site, a route, a chain block, a stream block | Refuse these client addresses with 403. |
| `compress` | `compress off\|gzip\|br\|zstd...` | a site, a route, a chain block | Compress responses with the first algorithm the client accepts. |
| `cors` | `cors off\|VALUE...` | a site, a route, a chain block | Answer CORS requests from these origins (* for any). |
| `crawlers` | `crawlers allow\|block\|pay` | a site, a route, a chain block | What AI crawlers get: allowed, blocked, or HTTP 402. |
| `plugin` | `plugin NAME`<br>`plugin NAME ARGS...` | a site, a route, a chain block | Run middleware NAME from an extension compiled in with allium build --with, with these arguments. |
| `use` | `use CHAINS...` | a site, a route, a chain block | Apply these middleware chains. |
| `proxy_protocol` | `proxy_protocol on\|off`<br>`proxy_protocol v1\|v2` | a site, a stream block, a proxy block, an upstream block | Read (site or stream, either version) or send (proxy) the PROXY protocol header: on or v1 sends the text line, v2 the binary header. |
| `methods` | `methods NAMES...` | a site, a route, a chain block, a cache block, a cors block | The methods allowed (others get 405), cached (cache) or allowed across origins (cors). |

### Proxy blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `balance` | `balance round-robin\|least-conn\|least-time\|ip-hash\|random\|first\|queue-depth`<br>`balance hash KEY` | a proxy block, an upstream block, an mcp block | How a backend is picked; round-robin by default. |
| `health` | `health PATH [every DURATION] [timeout DURATION] [expect STATUS] [service VALUE]` | a proxy block, an upstream block, an mcp block | Active health checks: request this path on each backend, with tcp only connect, or with grpc ask the gRPC health service. |
| `mirror` | `mirror -> TARGET [percent NUMBER]` | a proxy block | Also send a copy of each request (or this percent of them) to this backend; its reply is ignored. |
| `breaker` | `breaker PERCENT [window DURATION] [min NUMBER] [open DURATION]` | a proxy block, an upstream block, a fastcgi, scgi or uwsgi block | Answer 503 for a while, without asking a backend, once this percent of recent requests failed. |
| `retry_budget` | `retry_budget PERCENT [min NUMBER]` | a proxy block, an upstream block, a fastcgi, scgi or uwsgi block | Let retries add at most this percent to recent requests, plus min a second. |
| `slow_start` | `slow_start DURATION` | a proxy block, an upstream block | Ramp a backend that comes back up from almost no requests to its full weight over this time. |
| `sticky` | `sticky cookie NAME [ttl DURATION]` | a proxy block, an upstream block | Send each client back to the backend that answered it first, by a cookie. |
| `retries` | `retries NUMBER` | a proxy block, an upstream block, an mcp block | How many other backends to try when one fails. |
| `connect_timeout` | `connect_timeout DURATION` | a proxy block, an upstream block, an mcp block, a fastcgi, scgi or uwsgi block | How long to wait for a backend connection. |
| `generation_timeout` | `generation_timeout DURATION` | a proxy block, an mcp block | How long an LLM response may stream, separate from read_timeout. |
| `accel_redirect` | `accel_redirect on\|off` | a proxy block, a fastcgi, scgi or uwsgi block | Follow the backend's X-Accel-Redirect header: route the request again to the path or named route it gives, in place of the reply. |
| `stream` | `stream on\|off` | a proxy block, an mcp block | Pass the response through unbuffered (Server-Sent Events, token streams). |
| `stream_requests` | `stream_requests on\|off` | a proxy block, an upstream block | Send request bodies to the backend as they arrive, not read whole first (HTTP/1.1 clients). |
| `websocket` | `websocket on\|off` | a proxy block, an upstream block | Whether WebSocket upgrades are proxied (on by default). |
| `header_up` | `header_up NAME [VALUE]` | a proxy block, an upstream block, an mcp block | Set a header on requests to the backend, or remove it with -Name. |
| `header_down` | `header_down NAME [VALUE]` | a proxy block, an upstream block, an mcp block | Set a header on responses from the backend, or remove it with -Name. |
| `keepalive` | `keepalive NUMBER` | a proxy block, an upstream block, an mcp block | Idle connections kept open to each backend. |
| `tls_verify` | `tls_verify on\|off` | a proxy block, an upstream block, a provider block | Whether the certificates of TLS backends and providers are verified (on by default). |
| `tls_ca` | `tls_ca PATH` | a proxy block, an upstream block, a provider block | Trust the PEM certificates in this file for TLS backends and providers, instead of the system's. |
| `tls_server_name` | `tls_server_name NAME` | a proxy block, an upstream block, a provider block | The name sent to TLS backends and providers (SNI) and checked in their certificates, instead of the host. |
| `tls_client` | `tls_client CERT KEY` | a proxy block, an upstream block, a provider block | A certificate and key to present to TLS backends and providers that ask for one. |
| `pass_host` | `pass_host on\|off` | a proxy block, an upstream block, an mcp block | Send the client's Host header to the backend (on by default). |
| `forwarded` | `forwarded on\|off` | a proxy block, an upstream block, an mcp block | Also send the standard Forwarded header (RFC 7239) to the backend (off by default). |
| `fail_after` | `fail_after NUMBER` | a proxy block, an upstream block, an mcp block | Mark a backend down after this many failed requests in a row. |
| `fail_timeout` | `fail_timeout DURATION` | a proxy block, an upstream block, an mcp block | How long a failed backend stays marked down. |
| `strip_prefix` | `strip_prefix PATH` | a proxy block, an mcp block, a files block | Remove this prefix from the path before proxying, or before looking the file up (nginx's alias). |
| `add_prefix` | `add_prefix PATH` | a proxy block, an mcp block | Add this prefix to the path before proxying. |
| `load_header` | `load_header NAME` | a proxy block, an upstream block | The backend response header that reports its queue depth or load. |

### Upstreams

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `discover` | `discover srv NAME [scheme VALUE] [every DURATION] [resolver VALUE]`<br>`discover dns NAME PORT [scheme VALUE] [every DURATION] [resolver VALUE]` | an upstream block | Find backends in DNS: SRV records, or the A and AAAA records of a name on a port, looked up again every 30s (or every). |
| `server` | `server TARGET [weight NUMBER] [max_fails NUMBER] [backup] [down]` | an upstream block | One backend of the upstream. |

### Streams

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `sni` | `sni HOSTS... -> TARGET...` | a stream block | Pass TLS connections whose server name is one of these hosts through to these backends, undecrypted. |
| `protocol` | `protocol tcp\|udp` | a stream block | Whether the stream relays TCP connections (the default) or UDP datagrams. |

### tls blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `cert` | `cert PATH` | a tls block | The certificate chain file (PEM). |
| `key` | `key PATH` | a tls block | The private key file (PEM). |
| `protocols` | `protocols tls1.2\|tls1.3...` | a tls block | The TLS versions offered: both by default; TLS 1.3 is always on, so tls1.3 alone turns TLS 1.2 off. |
| `ciphers` | `ciphers NAMES...` | a tls block | The cipher suites accepted (TLS 1.3, TLS 1.2 or both), in Allium's order of preference. |
| `client_ca` | `client_ca PATH [optional]` | a tls block | Require (or with optional, request) client certificates signed by this CA. |
| `ocsp` | `ocsp on\|off` | a tls block | Staple OCSP responses (on by default). |
| `challenge` | `challenge http-01\|tls-alpn-01` | a tls block | The ACME challenge for automatic certificates: http-01 on port 80 (the default) or tls-alpn-01 on port 443. |
| `on_demand` | `on_demand on\|off` | a tls block | Get a certificate for each host name at its first handshake. |
| `ask` | `ask URL` | a tls block | With on_demand: allow a name only when this URL answers 2xx to ?domain=NAME. |
| `dns` | `dns cloudflare TOKEN`<br>`dns rfc2136 SERVER [key VALUE] [secret VALUE] [algorithm VALUE]`<br>`dns desec TOKEN`<br>`dns digitalocean TOKEN`<br>`dns route53 KEY SECRET [zone VALUE]`<br>`dns exec COMMAND` | a tls block | Solve ACME DNS-01 challenges (and so get wildcard certificates) through this DNS provider. |

### files blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `browse` | `browse on\|off` | a files block | List directories that have no index file. |
| `hide` | `hide PATTERNS...` | a files block | Never serve files matching these patterns. |
| `precompressed` | `precompressed on\|off` | a files block | Serve file.gz, file.br or file.zst next to a file when the client accepts it. |
| `etag` | `etag on\|off` | a files block | Send ETag headers (on by default). |

### cache blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `size` | `size SIZE` | a cache block | The memory the cache may use. |
| `ttl` | `ttl DURATION` | a cache block | How long a response is cached when it doesn't say. |
| `key` | `key PARTS...` | a cache block | What a cached response is keyed by; {method}{host}{uri} by default. |
| `stale` | `stale DURATION` | a cache block | Serve stale entries this long while revalidating or when the backend fails. |
| `disk` | `disk PATH [max SIZE]` | a cache block | Also cache on disk in this directory. |
| `coalesce` | `coalesce on\|off` | a cache block | Send one backend request for concurrent misses on a key (on by default). |
| `semantic` | `semantic exact\|similar` | a cache block | Cache LLM responses by normalised request (exact) or by similarity. |
| `embeddings` | `embeddings URL [model VALUE]` | a cache block | The embeddings endpoint used by semantic similar, and the model it is asked for. |
| `threshold` | `threshold DECIMAL` | a cache block | How similar two requests must be (0 to 1) for semantic similar. |

### fastcgi, scgi and uwsgi blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `param` | `param NAME VALUE` | a fastcgi, scgi or uwsgi block | Set a CGI variable sent to the server. |
| `split` | `split SUFFIX` | a fastcgi, scgi or uwsgi block | Split PATH_INFO after this suffix, such as .php. |

### cors blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `headers` | `headers NAMES...` | a cors block | The request headers allowed. |
| `expose` | `expose NAMES...` | a cors block | The response headers a page may read (Access-Control-Expose-Headers). |
| `credentials` | `credentials on\|off` | a cors block | Allow credentials. |
| `max_age` | `max_age DURATION` | a cors block | How long browsers may cache the preflight answer. |

### compress blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `types` | `types NAMES...` | a compress block | The content types compressed (text, JSON, JavaScript and SVG by default). |
| `level` | `level NUMBER` | a compress block | The compression level. |
| `min_size` | `min_size SIZE` | a compress block | Don't compress responses smaller than this. |

### crawlers blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `allow` | `allow NAMES...` | a crawlers block | These crawlers are allowed. |
| `block` | `block NAMES...` | a crawlers block | These crawlers get 403. |
| `pay` | `pay NAMES...` | a crawlers block | These crawlers get 402 Payment Required. |
| `price` | `price VALUE` | a crawlers block | The price stated in 402 answers. |
| `ranges` | `ranges PATH` | a crawlers block | A file of crawler address ranges (a name, then its CIDR ranges, per line); a client naming a listed crawler from elsewhere gets 403. |
| `robots` | `robots on\|off` | a crawlers block | Serve a generated robots.txt that states these rules. |
| `llms_txt` | `llms_txt PATH` | a crawlers block | Serve this file as /llms.txt. |

### mcp blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `allow_tools` | `allow_tools NAMES...` | an mcp block | Only these tools may be called. |
| `deny_tools` | `deny_tools NAMES...` | an mcp block | These tools may not be called. |

### provider blocks

| Setting | Written as | Allowed in | What it does |
|---|---|---|---|
| `cluster_domain` | `cluster_domain NAME` | a provider block | Kubernetes: the cluster domain of service names, instead of the one resolv.conf searches (cluster.local). |
| `token_file` | `token_file PATH` | a provider block | Kubernetes: send the bearer token in this file, instead of the pod's service-account token. |
<!-- settings:end -->

## Design notes

The format's choices, and what was considered instead. The designer chose an
AIL-like data format on 2026-12-04 (v1 spec, section 4.1); the details below
are the implementer's.

- **One setting per line, values unquoted.** nginx's `;` and braces add
  punctuation without adding meaning, and Caddy's directive blocks need
  braces too. Indentation already shows the structure, as in AIL.
  *Rejected:* braces (two ways to show one thing), YAML (implicit typing, such
  as `no` becoming false, and significant `-`), TOML (deep nesting is verbose).
- **Typed values with units.** `10s`, `64kb` and `100/min` say what they are;
  a bare `10` for a timeout is an error rather than a guess at seconds.
  *Rejected:* nginx's bare numbers and `m` meaning both minutes and megabytes.
- **Automatic HTTPS for domains only.** A domain can get a public certificate;
  ports, IP addresses and `localhost` cannot, so they stay plain HTTP rather
  than failing at startup.
- **Order never decides routing.** Every conflict that order would settle in
  nginx is a fixed rule here, or an error. *Rejected:* nginx's mix of longest
  prefix and first matching regex, which depends on order and surprises
  people; the importer keeps nginx's behaviour by nesting copies of regex
  locations (see [nginx-import.md](nginx-import.md)).
- **Every problem at once.** `allium check` reports all problems, up to 50, so
  one run fixes a file. *Rejected:* stopping at the first error, as nginx does.
- **A table of settings drives checking, errors and these docs.** A setting
  added to `config/schema.ail` is checked, suggested in did-you-mean errors,
  and listed above without further code; a test fails if this page falls
  behind.
