# The configuration assistant

Two commands help you read and write `allium.conf` without leaving the
terminal. `allium explain` says in plain language what a configuration
does, or what happens to one request. `allium suggest` turns a goal written
in your own words into the lines that reach it, and reviews a configuration
for likely mistakes.

Both are rule-based and work entirely offline. No model is asked, nothing
is sent over the network, and the same input always gives the same answer
(v1 spec, section 3.12). Everything they say is built from the same checked
model and route tree that `allium run` serves, so an explanation can't
drift from what the server does.

## Explaining a configuration

```
allium explain [FILE]
```

`explain` checks the file as `allium check` does, then walks through it in
order: the global block, each site with its routes, then upstreams, chains
and streams. Each setting is shown as written, with a sentence on what it
does.

Take this file:

```
upstream app
    server 10.0.0.11:8080
    server 10.0.0.12:8080
    balance least-conn

# The public site.
example.com, www.example.com
    root /srv/site
    files
    limit 100/min per ip burst 20

    # The API goes to the app.
    /api/*
        proxy -> app
```

```
$ allium explain allium.conf
allium.conf: 1 site, 1 route, 1 upstream

Site example.com, www.example.com (allium.conf:7)
  Answers example.com and www.example.com over HTTPS on port 443, with a
  certificate Allium gets and renews by itself over ACME (automatic HTTPS).
  Plain HTTP on port 80 is redirected to HTTPS.
  - root /srv/site
      Static files and scripts are looked up under /srv/site.
  - files
      Serves static files from the root directory.
  - limit 100/min per ip burst 20
      At most 100 requests a minute from each client address, with bursts of up
      to 20 more; requests above that get 429 Too Many Requests.

  Route /api/* (allium.conf:13)
    Takes paths that start with /api/.
    - proxy -> app
        Requests are sent to upstream app (2 backends, least-conn).

Upstream app (allium.conf:1)
  2 backends, picked by the fewest open requests (least-conn).
    - 10.0.0.11:8080 over plain HTTP
    - 10.0.0.12:8080 over plain HTTP
  - balance least-conn
      Backends are picked by the fewest open requests (least-conn).
```

It also points out what is easy to miss, such as a site with no handler,
whose every request gets 404.

## Explaining one request

```
allium explain [FILE] --url URL [--method METHOD] [--header NAME:VALUE]... [--from IP]
```

With `--url`, `explain` answers the question people most often ask of a
server's configuration: what happens to *this* request? It picks the site
and route exactly as the server does, then lists every setting in force for
the request, inherited ones included, and names what answers it.

```
$ allium explain --url https://example.com/api/users
GET /api/users for host example.com
  Site: example.com, www.example.com (allium.conf:7), port 443 over HTTPS.
  Route: /api/* (allium.conf:13).
    It takes paths that start with /api/.
    Routes are tried in a fixed order: `when` routes first, then exact paths,
    then the longest prefix, then patterns. The order in the file never matters.

  Settings in force (the route's own, and those it inherits):
    - root /srv/site
        Static files and scripts are looked up under /srv/site.
    - limit 100/min per ip burst 20
        At most 100 requests a minute from each client address, with bursts of
        up to 20 more; requests above that get 429 Too Many Requests.
    - proxy -> app
        Requests are sent to upstream app (2 backends, least-conn).

  Answered by: proxy -> app
```

The URL may leave out parts:

| Written | Means |
|---|---|
| `https://example.com:8443/a?x=1` | exactly that scheme, host, port, path and query |
| `example.com/a` | the HTTPS site for the host if there is one, else the plain HTTP site |
| `/a` | the site that answers any host; with only one site, that site |

`--method`, `--header` (repeat it for more) and `--from` give what `when`
routes and `allow` or `deny` lines test, so a request with `--header
X-Beta:1` takes a `when header X-Beta = 1` route. A plain HTTP request for
a site with automatic HTTPS is explained as the redirect it gets.

## Settings for a goal

```
allium suggest GOAL... [-c FILE]
```

Describe what you want in a few words. `suggest` finds the recipes that fit,
best first (at most three), and shows each with what it does and the lines
to add. With a configuration (`-c FILE`, or `allium.conf` in the current
directory when there is one), each suggestion names the site or block to add
it to, and says when the file already has the setting and where. Next to the
file above:

```
$ allium suggest rate limit my api
1. Rate-limit clients (rate-limit)
  Each client address may make 100 requests a minute, with bursts of 20 more;
  requests above that get 429 Too Many Requests. Use per key to count by API key
  instead.

  Add to site example.com (allium.conf:7), or to one of its routes:

      limit 100/min per ip burst 20

  Your configuration already has limit at allium.conf:10.
```

Goals are matched by their words, so "password protect the site",
"wordpress", "block AI crawlers" and "limit LLM tokens per customer" all
find their recipe. Each recipe also has a short name, which works as a goal
on its own: `allium suggest php`. `allium suggest` with no goal and no
configuration lists them all: HTTPS and certificates, proxying and load
balancing, static sites and single-page apps, authentication, rate limits,
IP and country rules, CORS, compression and caching, WebSocket, redirects,
security headers, logs, metrics and tracing, the admin API, the AI gateway
(token quotas, semantic cache, MCP, AI crawlers, `llms.txt`), TCP streams,
wildcard certificates and more.

Every recipe's lines are checked with the same rules as `allium check` in
the test suite, so a suggestion is always a valid configuration. Change the
names, paths and addresses in it to yours.

A goal that no recipe fits exits with code 6 and says so.

## Reviewing a configuration

```
allium suggest -c FILE
```

With a configuration and no goal, `suggest` reviews it. A file with errors
gets the same report as `allium check`, since those come first. A valid
file gets one line per finding, in the same `FILE:LINE:COL` form as errors,
with the line to add under it when one fits:

```
$ allium suggest -c allium.conf
allium.conf:1:1: consider: upstream app has 2 backends and no health check, so a backend that is down still gets requests until they fail
    add: health /healthz every 10s
allium.conf:7:1: consider: browsers are not told to keep to HTTPS (no hsts); after the first visit, hsts stops a downgrade to plain HTTP
    add: hsts 365d
allium.conf:7:1: consider: no email is set for the ACME account, so nobody is told when a certificate can't be renewed; add it to the global block
    add: email admin@example.com
```

`fix` marks a likely mistake; `consider` marks an improvement worth a look.
The review checks for:

| Kind | Finding |
|---|---|
| fix | `tls_verify off`: backend certificates are not checked |
| fix | `auth basic` or `auth keys` on a site with no HTTPS (other than localhost) |
| fix | `limit` or `tokens` counted per API key without `auth keys`, so made-up keys get fresh budgets |
| fix | `cors *` with `credentials on`, which browsers refuse |
| fix | a site with no handler and no routes, so every request gets 404 |
| consider | several backends with no `health` check |
| consider | an upstream or chain that nothing uses |
| consider | an HTTPS site without `hsts` |
| consider | automatic certificates without an `email` for expiry notices |
| consider | `browse on`, which lists every file in a directory |
| consider | an MCP gateway with no `allow_tools` list |
| consider | caching on a site that signs users in, with a cache key that ignores the user |

A clean file says `nothing to suggest`. The review never changes the file;
the exit code is 0 whether or not it finds something, and 1 only when the
file itself is invalid.

## For agents and scripts

Both commands write plain text to standard output and keep to the exit
codes in [cli.md](cli.md#exit-codes): 0 when they answered, 1 for a
configuration that can't be read or is invalid, 2 for a wrong command line
(such as a URL that is not HTTP), and 6 when `suggest` has nothing for the
goal. Review lines start with `FILE:LINE:COL:` like `allium check` errors,
so the same tools can jump to them.

## Where it lives

The code is the `assist/` module: `explain.ail` (whole configurations and
the sentence for each setting), `request.ail` (`--url`), `recipes.ail` (the
goals and their lines) and `suggest.ail` (matching goals, and the review).
A new recipe is one entry in `recipes.ail`; its lines are checked by
`every_recipe_is_valid`. A setting without a sentence of its own in
`explain.ail` is described by its line in `config/schema.ail`, the same one
[config.md](config.md) shows.
