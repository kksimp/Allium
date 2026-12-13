# Moving from nginx

`allium import` converts an nginx configuration into an `allium.conf` that
behaves the same way:

```sh
allium import /etc/nginx/nginx.conf -o allium.conf
allium check allium.conf
```

It follows `include` lines, keeps your comments next to the settings they
describe, and lists on standard error every directive it could not convert,
with its file and line. Each of those also stays in the output as a comment,
so nothing disappears without a trace:

```
not converted: nginx.conf:41: if ($http_user_agent ~ bot): no Allium equivalent
allium import: 1 directive was not converted; the output marks each with a comment
```

The exit code says how it went: 0 when everything converted, 4 when some
directives need your attention, 1 when the nginx file can't be read or parsed
(nginx would refuse it too: a directive with no value, such as
`proxy_next_upstream_tries ;`, is reported with its line).
`--all` also lists the directives that were left out because Allium needs no
setting for them, such as `sendfile on`.

## An example

```nginx
upstream api {
    server 127.0.0.1:3000;
    keepalive 16;
}

server {
    listen 80;
    server_name app.example.com;
    root /srv/app/dist;

    location / {
        try_files $uri $uri/ /index.html;
    }

    location /api/ {
        proxy_pass http://api/;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
}
```

becomes

```
upstream api
    server 127.0.0.1:3000
    keepalive 16

http://app.example.com
    root /srv/app/dist
    try {path}, {path}/, /index.html
    files
    /api/*
        proxy -> api
            strip_prefix /api/
            header_up X-Forwarded-For {forwarded_for}
    # nginx redirects /api to /api/, the location that passes it on
    /api
        redirect -> /api/{query_suffix} 301
```

The five reference configurations of the v1 acceptance suite, and what each
converts to, are in [tests/nginx/](../tests/nginx/) and
[testdata/](../testdata/) (`nginx-*.golden`). The same sites written by hand,
the way you would write them for Allium from the start, are in
[examples/](../examples/). Configurations in the shape applications ship
(WordPress, Laravel, a certbot-managed site, an application proxy) are in
[tests/nginx/apps/](../tests/nginx/apps/), with their conversions in
`testdata/nginx-app-*.golden`.

## Tried on real configurations

Beyond the reference sites, `allium import` is tried on the configurations
people actually run: the defaults of Debian, Ubuntu and Alpine and nginx's
own, what `certbot --nginx` writes, and the nginx configurations that
Mastodon, Nextcloud, GitLab, Discourse, PeerTube, Magento, WordPress,
Laravel, Django with gunicorn, Grafana, Jenkins, Vaultwarden, Synapse,
Immich and the h5bp server configs publish. Every conversion loads with
`allium check`; what it can't convert is listed, never written as a setting
that would fail to load.

## Checked against nginx

The acceptance suite ([tests/nginx/run.sh](../tests/nginx/run.sh)) serves each
reference configuration three ways: with nginx itself, converted by
`allium import` and served by Allium, and as the hand-written example served
by Allium. All three get the same requests (135 checks over the five sites:
redirects, caching headers, compression, ranges and validators, the SPA
fallback, the API proxy and its headers, load balancing and failover,
WebSockets, PHP through a real PHP-FPM, the TLS and UDP streams, and the rate
limit's burst) and must give the same answers. A conversion that nginx and
Allium answer differently is a bug in Allium or in `allium import`.

[tests/nginx/apps/compare.py](../tests/nginx/apps/compare.py) does the same
for the patterns application configurations use: certbot's host redirects,
proxy headers a location inherits from its server or replaces, `alias`, the
WebSocket map, `try_files` falling back to a named location, error pages
on proxied replies, and downloads sent by `X-Accel-Redirect` from an
internal location, with media types and a `set` constant.

## How the conversion keeps nginx's behaviour

The converted file says what nginx did, even where Allium's defaults differ.

- **Addresses are explicit.** A server listening on 80 becomes
  `http://example.com`, one listening on 443 with `ssl` becomes
  `https://example.com` with its certificate, so the converted site doesn't
  start redirecting to HTTPS on its own. Once it works, you can replace both
  with a plain `example.com` and let Allium manage the certificate.
- **`location /` is the site itself.** Its settings become the site's own,
  which every other route inherits, and the locations nested in it become
  routes of the site. Where nginx's other locations would not
  have them, the routes say so: a route of a site with `try` gets `try off`
  unless its location had a `try_files` of its own.
- **Internal redirects work the same way.** The last entry of `try`, and a
  directory's index file, route the request again, as nginx's `try_files` and
  `index` do: `try {path}, /index.php?{query}` runs `index.php` in the
  `~ \.php$` route, and `index index.php` never sends the script's source.
- **Regex locations keep their priority.** nginx checks regex locations before
  a plain prefix location, while Allium checks the longest prefix first. So
  each regex location is also copied inside every plain prefix route of the
  same server, with a comment saying why. `^~` locations need no copies. A
  copy inside a route that proxies serves files, as the regex location did.
- **A proxied prefix redirects its bare path.** nginx answers `/api` with a
  redirect to `/api/` when `location /api/` proxies (or passes to FastCGI);
  the conversion adds the exact route `/api` with that redirect.
- **The Host header.** nginx sends the backend's own name as `Host` unless
  told otherwise; Allium sends the client's. A `proxy_pass` with no
  `proxy_set_header Host` therefore gets `pass_host off`.
- **Path rewriting in `proxy_pass`.** `location /api/ { proxy_pass
  http://app/; }` removes `/api/` before proxying; the conversion writes
  `strip_prefix /api/` (and `add_prefix` when the URL has a longer path).
- **Settings in the `http` block** that apply to every server, such as
  `gzip` or `add_header`, are copied into each site that doesn't set its own.
  Timeouts, body size and logs go to the `global` block.
- **Static files.** A server with a `root` and no other handler serves files,
  as nginx does; the conversion adds `files` to make that explicit.
- **nginx's defaults are written out where Allium's differ.** `limit` lines
  get `status 503` (nginx's `limit_req_status`; Allium's own default is 429),
  `compress` gets `min_size 20b` (nginx's `gzip_min_length`; Allium's is
  512 bytes), and an `add_header Cache-Control` beside `expires` becomes
  `header +Cache-Control`, adding to the max-age as nginx does rather than
  replacing it.
- **Backend settings are inherited as nginx inherits them.** A location
  gets its server's `proxy_set_header`, `fastcgi_param` and timeout lines
  unless it sets its own, so each converted route's proxy or FastCGI block
  holds what nginx would send. As in nginx, a location with any
  `proxy_set_header` of its own inherits none of the server's.
- **certbot's redirects.** The `if ($host = example.com) { return 301
  https://$host$request_uri; }` blocks that `certbot --nginx` writes become a
  redirecting site for each host, and certbot's
  `/etc/letsencrypt/options-ssl-nginx.conf` is converted even on a machine
  that doesn't have the file.
- **Catch-all servers that refuse unknown hosts.** A default server whose
  only job is `return 444` or `ssl_reject_handshake on` needs no site:
  Allium answers hosts that no site names with 404 (421 over TLS). The
  conversion leaves a comment where the server was.
- **`alias`.** `location /static/ { alias /srv/app/static/; }` becomes
  `files /srv/app/static/` with `strip_prefix /static/`, so the file is looked
  up without the route's prefix.
- **Error pages and backends.** nginx puts its `error_page` pages on a
  proxied or FastCGI reply only with `proxy_intercept_errors on`
  (`fastcgi_intercept_errors on`); otherwise a backend's own 404 or 500
  reaches the client, and only the 502 and 504 nginx makes when the backend
  fails get the page. Allium's `errors` apply to every reply, so a route that
  passes requests on gets `errors` for 502 and 504 only, or `errors off`.
- **Internal locations and X-Accel-Redirect.** An `internal` location becomes
  a route with `internal on`, which only internal redirects reach. nginx
  follows a backend's `X-Accel-Redirect` header unless told not to; Allium
  does with `accel_redirect on`, which the conversion writes in the proxy and
  FastCGI blocks of each server that has an internal location (Discourse's
  and GitLab's downloads), unless `proxy_ignore_headers X-Accel-Redirect`
  turns it off. Routes nested in an internal one get `internal off`, since
  nginx locations don't inherit it.
- **Log formats.** A `log_format` becomes a log `template`, including the
  backend's status, time and headers (`$upstream_status`,
  `$upstream_response_time`, `$upstream_http_*`) and the reply's headers
  (`$sent_http_*`). Times keep nginx's unit, seconds with three decimals.
  `/dev/stdout` and `/dev/stderr` become `stdout` and `stderr`.
- **Media types.** A `types` block adds `media_type` lines to Allium's
  built-in table, which has nginx's usual types already; `default_type`
  becomes `default_media_type`.
- **Constants.** A server-level `set $public /var/www/app/public;` whose
  variable is set nowhere else is written in where it is used, so
  `root $public;` becomes `root /var/www/app/public`.
- **Cache times.** Allium caches every cacheable status for one `ttl`; the
  conversion keeps the time nginx's `proxy_cache_valid` gives 200 replies.
- **One error log.** Allium writes one error log, in the global block. Of
  several `error_log` lines at the main and `http` levels the last is used;
  with none there, the first server's moves to the global block.
- **Include files.** Standard include files are recognised by name or full
  path (`/etc/nginx/mime.types`), and Debian's `snippets/fastcgi-php.conf`
  becomes `split .php`. A file of one server's settings, as some applications
  ship for `include` (Magento's `nginx.conf.sample`), converts as one server
  on port 80.
- **The listen address.** When every `listen` names the same address
  (`listen 127.0.0.1:8080`), it becomes the global `bind`. Allium listens on
  one address for all its ports, so listen lines naming different addresses
  are reported.

## What maps to what

| nginx | Allium |
|---|---|
| `listen`, `server_name` | the site's addresses; an address in every listen line becomes the global `bind`; `backlog=N` and `reuseport` become the global `backlog` and `reuse_port` |
| `root`, `index`, `try_files` | `root`, `index`, `try` |
| `location = /x`, `location /x/`, `location ^~ /x/` | routes `/x`, `/x/*` |
| `location ~ re`, `location ~* re` | routes `~ re`, `~* re` |
| `location @name`, `try_files $uri @name` | the named route `@name`, `try {path}, @name` |
| `proxy_pass`, `grpc_pass` | `proxy ->` (an upstream name, or the URL) |
| `proxy_set_header` | `header_up` (Host, Upgrade and Connection are handled for you) |
| `proxy_hide_header`, `fastcgi_hide_header` | `header_down -NAME`; `header -NAME` |
| `alias` (in a prefix location) | `files PATH` with `strip_prefix` |
| `internal` | `internal on`; `accel_redirect on` for the server's backends |
| `types { text/javascript mjs; }`, `default_type` | `media_type mjs -> text/javascript`, `default_media_type` |
| `listen ... proxy_protocol` | `proxy_protocol on` in the site |
| `proxy_connect_timeout`, `proxy_read_timeout` | `connect_timeout`, `read_timeout` in the proxy block |
| `fastcgi_connect_timeout`, `fastcgi_read_timeout` (and scgi, uwsgi) | `connect_timeout`, `read_timeout` in the fastcgi block |
| `proxy_buffering off` | `stream on` |
| `proxy_request_buffering off` | `stream_requests on` |
| `proxy_next_upstream_tries`, `proxy_ssl_verify`, `proxy_ssl_trusted_certificate`, `proxy_ssl_name` | `retries`, `tls_verify`, `tls_ca`, `tls_server_name` (a name with a variable is dropped) |
| `proxy_cache`, `proxy_cache_path`, `proxy_cache_valid`, `proxy_cache_key`, `proxy_cache_lock` | a `cache` block: `disk`, `ttl`, `key`, `coalesce` |
| `upstream { server ...; least_conn; ip_hash; hash; keepalive; }` | `upstream` with `server`, `balance`, `keepalive` |
| `server ... weight= max_fails= fail_timeout= backup down` | `server ... weight max_fails backup down`, `fail_timeout` |
| `health_check` (nginx Plus) | `health PATH every DURATION` |
| `fastcgi_pass`, `fastcgi_param`, `fastcgi_index`, `fastcgi_split_path_info` | `fastcgi ->` with `param`, `index`, `split` |
| `scgi_pass`, `uwsgi_pass` and their `_param` lines | `scgi ->`, `uwsgi ->` with `param` |
| `sub_filter A B` | `replace A B` (every match, in every text type) |
| `limit_except GET { deny all; }` | `methods GET` |
| `set_real_ip_from`, `real_ip_header` (at any level) | `trusted_proxies`, `client_ip_header` in `global` |
| `return 301 URL`, `return 200 "text"` | `redirect -> URL 301`, `respond 200 text` |
| `rewrite re to permanent`, `redirect`, `last`, `break` | `redirect ~ re -> to 301`, `302`, or `rewrite ~ re -> to` |
| `add_header`, `expires` | `header` (`+Cache-Control` beside `expires`), `expires` |
| `gzip`, `gzip_types`, `gzip_comp_level`, `gzip_min_length`, `gzip_static` | `compress gzip` with `types`, `level`, `min_size`; `precompressed` |
| `brotli`, `zstd` and their `_comp_level`, `_min_length`, `_static` | `br`, `zstd` in `compress`, sharing gzip's `level` and `min_size` |
| `etag off` | `etag off` in the files block |
| `limit_req_zone`, `limit_req`, `limit_req_status` | `limit RATE per ip burst N nodelay status 503` |
| `allow`, `deny` | `allow`, `deny` |
| `auth_basic`, `auth_basic_user_file` | `auth basic FILE realm "..."` |
| `ssl_certificate`, `ssl_certificate_key`, `ssl_protocols`, `ssl_ciphers`, `ssl_stapling`, `ssl_client_certificate`, `ssl_verify_client` | `tls` with `cert`, `key`, `protocols` (only for `TLSv1.3` alone: Allium offers TLS 1.2 and 1.3 by default), `ciphers` (only the suites Allium has; OpenSSL aliases such as `HIGH` are dropped), `ocsp`, `client_ca` |
| `http2`, `http3`, `quic_retry`, `ssl_early_data` | `http2`, `http3`, `http3_retry`, `http3_early_data` (early data over QUIC only) |
| `client_max_body_size` | `max_body` |
| `keepalive_timeout`, `client_header_timeout`, `client_body_timeout`, `send_timeout` | `idle_timeout`, `header_timeout`, `read_timeout`, `write_timeout` |
| `access_log`, `log_format`, `error_log` | `log` (with a `template` for custom formats), `error_log` |
| `error_page 404 /404.html` | `errors 404 -> /404.html` (see below for proxied routes) |
| `autoindex on` | `files` with `browse on` |
| `user`, `worker_processes` | `user`, `workers` in `global` |
| `stream { server { listen; proxy_pass; ssl_certificate; } }` | `stream :PORT` with `proxy` and `tls` |

nginx variables become placeholders: `$host` is `{host}`, `$request_uri`
`{uri}`, `$uri` `{path}`, `$args` `{query}`, `$remote_addr` `{remote_ip}`,
`$http_x_name` `{header.X-Name}`, `$1` `{1}`, and so on (the full list is in
[config.md](config.md#placeholders)).

## What is left out

Directives that tune nginx's own machinery are dropped, because Allium does
the work without being told: `sendfile`, `tcp_nopush`, `aio`,
`worker_connections`, `pid`, buffer sizes, temporary file settings, hash
table sizes, `resolver`, `ssl_session_cache`, `log_not_found`,
`charset utf-8` and the like. `--all` lists each one with the reason.

These are reported as not converted, because Allium has no equivalent yet or
they change behaviour in ways a converter shouldn't guess: `if` (except
certbot's host redirects), `set` (except a server-level constant), `map` (except the WebSocket
`$http_upgrade` map, under any name), `geo`, an `error_page` that goes to a
named location, `limit_conn`, `limit_rate`, `limit_except` blocks other than `deny all`,
`ssi`, `return 444` outside a catch-all server, regular-expression server
names, variables in `proxy_pass`, TLS versions older than 1.2, unlimited
`client_max_body_size 0`, log formats with variables Allium doesn't have
(`$upstream_cache_status`, `$pipe`, or one a `map` defines), and timeouts that Allium sets per site
(`send_timeout`, `client_body_timeout`) inside a location.

Some nginx configurations can't load in Allium as written, so these are
reported too rather than converted:

- **Regular expressions that need PCRE.** Allium's engine runs in linear
  time, so it has no lookahead (`(?!...)`) or backreferences. Nextcloud's
  `rewrite ^/(?!index|remote|...)` and Laravel's
  `location ~ /\.(?!well-known)` are examples; write the rule another way,
  usually as a route for the exception next to a pattern for the rest.
- **Template placeholders.** A `server_name` such as `${NGINX_HOST}` or
  `YOUR_SERVER_FQDN` comes from a template that was never filled in. Fill it
  in and import again.
- A location whose every directive is unconverted stays in the output as
  comments, since a route with no settings is not a valid configuration.
