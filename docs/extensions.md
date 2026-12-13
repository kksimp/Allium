# Extensions

An extension adds middleware, a configuration provider or a backend protocol
to Allium. It is an AIL module, compiled into the binary with
`allium build --with`, the way `xcaddy` builds Caddy with plugins. Nothing is loaded at run time, so an
extension runs as fast as Allium's own code and is checked by the same
compiler.

## Writing one

An extension is a directory of `.ail` files. The directory's name is the
module's name, and the module has one public function, `allium`, that says
what it adds:

```
greet/
    greet.ail
```

```ail
use ext
use msg

pub fn allium() ext.Extension
    ext.Extension(
        name: "greet",
        middleware: [ext.Middleware(name: "greet", run: greet)],
        providers: [ext.Provider(name: "greet", fetch: site)],
    )

## Answers /hello; every other request goes on unchanged.
fn greet(c ext.Call) ext.Step
    if c.req.path == "/hello"
        return ext.Step.Answer(msg.text(200, "hello, {c.args.join(" ")}\n"))
    ext.Step.Next(c.req)

## The configuration this provider serves for its endpoint.
fn site(endpoint str) str ! Fail
    "{endpoint}\n    respond 200 \"from the greet provider\"\n"
```

The interface is in [`ext/ext.ail`](../ext/ext.ail):

| Type | What it is |
|---|---|
| `ext.Extension` | The extension's `name`, its `middleware`, `providers` and `protocols` |
| `ext.Middleware` | A `name` and `run fn(Call) Step` |
| `ext.Call` | The request (`req`, a `msg.Request`) and the `plugin` line's arguments (`args`) |
| `ext.Step` | `Next(req)` passes the request on, changed or not; `Answer(reply)` answers it |
| `ext.Provider` | A `name` and `fetch fn(str) str ! Fail`: given the endpoint, the configuration it serves now |
| `ext.Protocol` | A URL `scheme` and `call fn(Upstream) msg.Reply ! Fail`: sends one request to a backend |
| `ext.Upstream` | The request (`req`, its body read whole), the backend's `host`, `port` and `path`, and `timeout_ms` (the route's `read_timeout`) |

Middleware may use any AIL module Allium uses, such as `msg` for requests and
replies, except `proxy` and `server`, which use the extensions themselves.
A directory name must be a lower-case AIL name; a `-` in it becomes `_`, and
the names of Allium's own modules (`config`, `proxy`, `server` and
the rest) are taken. A complete example is
[`tests/extensions/greet`](../tests/extensions/greet/greet.ail), which the
end-to-end tests build.

## Building Allium with it

```
allium build --with ./greet -o allium
```

`--with` takes a directory or a git URL (cloned with `git clone --depth 1`),
and may be repeated. The command copies the Allium source to a temporary
directory, adds each extension as a module, lists them in
`extensions/extensions.ail`, and builds the copy with the AIL compiler the
source pins. The source is the checkout the running `allium` was built from,
or `--src DIR`. The compiler is `--ail PATH` when given, else the one
`tools/ail.sh` sets up for the pin (not on Windows, where it needs bash),
else an AIL checkout in `AIL_ROOT` or `AIL_SRC`, beside the source
(`../ail`), in `~/.cache/allium/ail`, or on Windows in
`%LOCALAPPDATA%\allium\ail`, where `tools\ail.ps1` puts it (`ail.cmd`
there), else `ail` on `PATH`. A build
that fails prints the compiler's errors and exits 1.

`allium version` of the new binary is the same as the old one's; the
extensions compiled in are the ones its configuration can name.

## Using it

### Middleware

Middleware runs from a `plugin` line in a site, route or chain, with any
arguments after the name:

```
example.com
    plugin greet big world
    proxy -> 127.0.0.1:8080
```

`plugin` lines run in order, after authentication and rate limits and before
the redirects and the handler. Each one can change the request for the next
or answer it, and the first answer ends the chain.

### Providers

A provider is named in the global block, with its endpoint and how often to
ask it (every 10 seconds by default):

```
global
    provider plugin greet "example.com" every 30s
```

Its configuration is checked and served like any other provider's: a version
with a problem is refused, and the last good one stays.

### Backend protocols

A backend protocol serves the proxy targets written with its scheme, in a
`proxy` line or an `upstream` block's servers. Such an address always has a
port:

```
upstream cache
    server redis://10.0.0.5:6379/0
    server redis://10.0.0.6:6379/0

example.com
    /api/*
        proxy -> cache
```

Balancing, retries, circuit breakers, sticky sessions and metrics work as
for any backend. A protocol's failure counts against the backend like one
that can't be reached, and the request may go to the next backend. A
health check of such a backend (`health`) only checks that a TCP
connection opens. Only `proxy` takes these targets: `mirror`, `fastcgi`,
`mcp` and stream blocks refuse them.

### Checks

`allium check` and `allium run` refuse a `plugin` or `provider plugin` line
that names nothing in the binary, and a scheme no extension in it serves,
and say to build one with `allium build --with`.
