# Developing Allium

This page is for anyone changing Allium: how to build it, how to test it, how
the code is laid out, and the rules every change follows.

## Build and test

You need Linux or macOS (ARM64) with `git`, `bash` and `curl`. On Windows,
`powershell -ExecutionPolicy Bypass -File tools\test.ps1` runs the same steps
up to the CLI tests (it sets up the pinned AIL with `tools\ail.ps1`); the
shell step and the end-to-end tests need bash, so run `tools/test.sh` from Git
Bash or WSL2 for those. Under Git Bash the end-to-end tests also need a real
`python3` on `PATH` (the Microsoft Store alias doesn't run scripts), and the
checks that need HTTP/2 or PEM certificates in curl are skipped and counted,
since the curl that ships with Windows has neither (15 at present).

`.gitattributes` checks every text file out with LF line endings, whatever
`core.autocrlf` says, because the formatter, the golden files and the CLI tests
compare bytes. On Windows, a clone made before that file existed still has
CRLF files; clone again to get LF ones.

```sh
tools/test.sh
```

That one command does everything. The first time, it sets up the AIL
toolchain that Allium pins, which takes a few minutes; after that a full run
takes about a minute. It prints each step and every failure, and ends with
`tools/test.sh: all passed` or `tools/test.sh: FAILED`.

| Step | What it checks |
|---|---|
| pin | `.ail-version` and `AIL_COMMIT` in `version/version.ail` name the same AIL commit |
| fmt | every `.ail` file is in `ail fmt` layout |
| check | `ail check` over the package and the standalone programs |
| unit tests | every `@test` function, through `ail test` |
| shell | `bash -n` on every script |
| build | `ail build` writes `.build/allium` |
| cli tests | each `tests/cli/*.test` against `.build/allium` |
| e2e | starts `allium run` with a test backend and checks it with `curl` over HTTP/1.1, HTTPS and HTTP/2 (`tests/e2e/run.sh`; skipped without `curl` and `openssl`), then the AI gateway against a mock model server (`tests/e2e/ai.sh`) |

`tools/test.sh cli` rebuilds and runs only the command-line tests;
`tools/test.sh e2e` only the end-to-end ones. `tests/acme/run.sh` is run on
its own: it downloads Pebble and dnspython on first use, then gets a wildcard
certificate through DNS-01 and serves HTTPS with it.
`tests/h3/run.sh` is run on its own too: it installs aioquic in a throwaway
virtual environment and asks a running Allium for replies over HTTP/3, and
opens a WebSocket over HTTP/3 through it (`tests/h3/ws.py`). WebSockets over
HTTP/2 are part of the end-to-end tests (`tests/e2e/h2ws.ail`).
`tests/h3/netem.sh` times 20 MB HTTP/3 downloads with Linux `tc netem` on
the loopback device: no change, a 50 ms round trip, the same with 1% loss,
and a 50 Mbit/s link with a short queue. `--compare REF` runs each profile
on the commit `REF` too. It needs root and the netem and tbf qdiscs, so it
runs on a test machine (cloud containers have no netem).

`tests/nginx/run.sh` is the v1 acceptance suite (spec section 8). It serves
each reference nginx configuration with nginx, converted by `allium import`
with Allium, and as the hand-written example in `examples/` with Allium, and
checks all three against the same requests. It needs python3, nginx 1.25.1 or
later with the stream and ssl modules (name it with `NGINX=PATH` when it is
not the one on `PATH`) and php-fpm. `tests/nginx/run.sh allium 4` runs one
server and one configuration; example 1 uses ports 80 and 443, so it runs only
as root. A failure prints the scratch directory it kept, with the rendered
configurations and each server's log.

### Release builds

`tools/release.sh` builds the static binary for every platform into `dist/`,
twice each to prove the build is reproducible, and checks them;
`tools/docker.sh` builds and tests the container image from the Linux ones.
Neither publishes anything. See [install.md](install.md).

### The AIL toolchain

Allium is built with the AIL commit in `.ail-version`. `tools/ail.sh` puts that
toolchain in `~/.cache/allium/ail` and prints the path of its `ail` command, so
`$(tools/ail.sh --path) run main.ail` works anywhere. To use an AIL checkout
you already have, set `AIL_SRC=/path/to/ail`; the script moves it to the
pinned commit.

AIL builds itself from a published seed binary. Hosts that can't reach the
seed mirror (some cloud sandboxes) fall back to the *seed chain*: the script
downloads the oldest seed on AIL's GitHub releases and rebuilds the compiler
at the commit each later seed was cut from, about a minute per step, until it
reaches the pin. When AIL publishes a new seed to GitHub releases, the chain
in `tools/ail.sh` can be shortened.

To move Allium to a newer AIL, change `.ail-version` and `AIL_COMMIT`
together and run `tools/test.sh`. During development the pin may name an
unmerged kksimp/ail branch commit; a release pins a published seed or a `main`
commit (v1 spec, section 10).

## Layout

```
main.ail              the `allium` program: calls cli.run
ail.pkg               the package manifest and the capabilities Allium may use
.ail-version          the AIL commit Allium builds with
acme/                 automatic HTTPS: certificate storage, locks and renewal timing (docs/automatic-https.md)
dns01/                ACME DNS-01 challenges: the Cloudflare, RFC 2136, deSEC, DigitalOcean, Route 53 and command providers, the propagation check
cli/                  the command line (docs/cli.md), including `allium build --with`
ext/                  the interface extensions implement (docs/extensions.md)
extensions/           the extensions compiled in: none here; `allium build` rewrites it in its copy
msg/                  the request and reply every protocol shares, HTTP dates
http1/                HTTP/1.1: the strict request parser, the connection reader and writer, backend replies
route/                the serving plan: ports, certificates, sites, the route tree, conditions, placeholders, IP ranges
files/                static files: path safety, validators, ranges, listings, media types
mw/                   middleware: authentication, rate limits, CORS, rewrites, error pages, the HTTP cache
ai/                   the AI gateway (docs/ai.md): usage shapes, token quotas, the semantic cache, the MCP gateway, AI crawlers
proxy/                the reverse proxy: backend groups, balancing, health checks, the connection pool, FastCGI
quic/                 QUIC (RFC 9000, 9001, 9002): wire format, transport parameters, packet protection and key updates, ACK ranges, stream reassembly, loss recovery and NewReno, Retry, and the server connection with migration
h3/                   HTTP/3 frames and request checks (RFC 9114), and QPACK with a dynamic table for decoding (RFC 9204)
server/               `allium run`: listeners, the request pipeline, compression, access logs, the error log, automatic HTTPS and the local CA, reload, metrics, the admin API
assist/               `allium explain` and `allium suggest` (docs/assistant.md): sentences per setting, recipes, the review
config/               configuration (docs/config.md): read in this order
  syntax.ail          text to a tree of lines: indentation, comments, strings, `,` and `->`
  schema.ail          every setting: where it may appear, its forms, its docs
  values.ail          reading durations, sizes, rates, targets, matchers
  build.ail           the tree to the model, and every rule a file must follow
  model.ail           the structured model and its JSON form
  render.ail          the model written back as text, so JSON is checked as a file is
  diag.ail            problems, `FILE:LINE:COL` text, did-you-mean
  fmt.ail             `allium fmt`
  nginx.ail, import.ail   reading nginx files; `allium import`
  config.ail          the entry points: load, parse, format
fuzz.ail              fuzz properties for every parser, including those that read network bytes (tools/fuzz.sh)
testdata/             golden files: `allium import` of the reference configs, the settings tables
examples/             the five reference sites written by hand for Allium, checked by the acceptance suite
version/              the version and the AIL pin
tests/cli/            command-line tests, one file each
tests/extensions/     a sample extension, built into a second binary by the end-to-end tests
tests/e2e/            end-to-end tests: run.sh drives curl against `allium run`, backend.ail and fcgi.ail; ai.sh
                      tests the AI gateway against model.ail, a mock model and MCP server
tests/acme/           automatic HTTPS end to end: a wildcard certificate from Pebble through DNS-01 (run.sh, not in test.sh)
tests/nginx/          the v1 acceptance suite: the five reference nginx configurations (v1 spec, section 8),
                      acceptance.py with their requests and answers, and run.sh
tests/fuzz-seeds/     starting inputs for each fuzz property, and inputs that once failed (found-*)
tools/
  ail.sh              sets up the pinned AIL toolchain
  test.sh             the test suite
  fuzz.sh             runs every fuzz property with a kept corpus, one per core
  fuzz-seeds.py       writes tests/fuzz-seeds/, the inputs each fuzz property starts from
  gen-docs.sh         regenerates the settings tables in docs/config.md
  clitest/            runs tests/cli against a built binary
bench/
  run.sh              the benchmark harness (docs/benchmarks.md)
  versions.env        the exact version of every compared tool
  tools/TOOL/         each compared tool's configuration, per row
  images/             images built from source (H2O)
  report/             turns raw results into summary.md
  aiload/             the load client for the token-stream and MCP rows
  results/            committed results, one directory per run
docs/                 the documentation (docs/README.md)
```

Each later milestone adds its modules as directories (v1 spec, section
5.2). HTTP/2 comes from AIL's `std.net.http2`; the admin API is in
`server/admin.ail`; `h3` and `provider` are still to come. Each module has its
own `@test` functions; protocol modules are also tested against reference
clients such as curl and h2load.

## Writing tests

- **Unit tests** are `@test fn` functions next to the code they test.
- **Command-line tests** are files in `tests/cli/`. Each runs the built
  `allium` with some arguments and compares the exit code and the output
  (stdout, then stderr):

  ```
  # A missing file is a configuration error (exit 1) that names the file.
  args: check tests/cli/data/no-such.conf
  exit: 1
  ---
  tests/cli/data/no-such.conf: can't read the file: it does not exist
  ```

  An expected line ending in `...` matches any line that starts with the text
  before it; a last line of just `...` accepts whatever output is left.

- **Golden files** in `testdata/` hold output too long to write in a test,
  such as each reference nginx configuration converted by `allium import`.
  After a deliberate change, `AIL_UPDATE_GOLDEN=1 $(tools/ail.sh --path) test .`
  rewrites them; review the diff before committing.
- **Fuzz properties** are `@test` functions with parameters in `fuzz.ail`,
  one or more for every parser of input Allium does not control (the table
  in [SECURITY.md](../SECURITY.md#fuzzing) lists them). `ail test .` runs
  each on 100 generated inputs. `tools/fuzz.sh [SECONDS] [WORD...]` runs each
  as a coverage-guided fuzzer, one per core (`FUZZ_JOBS=N` to change that),
  keeps its corpus in `.fuzz-corpus/NAME/`, and stops a run that hangs. Each
  run starts from `tests/fuzz-seeds/NAME/`: real inputs of the format written
  by `tools/fuzz-seeds.py`, and `found-*` files, inputs that once failed,
  copied from a `crash-*` file so they are replayed first on every run. To
  fuzz a module's private function, make it `pub` with a line saying it is
  for fuzzing, and call it from `fuzz.ail`: properties only run from there.
  A new parser gets a property and seeds in the same change (v1 spec,
  section 3.10).

### Adding a configuration setting

1. Add a line to the table in `config/schema.ail`: its name, the blocks it may
   appear in, its forms and a one-line description. Checking, did-you-mean
   suggestions and the error hints follow from that line.
2. If it has a rule the form can't express, add it to `check_setting` in
   `config/build.ail`, with a test in `config/parse_test.ail`.
3. Run `tools/gen-docs.sh`, which rewrites the settings tables in
   `docs/config.md`; a test fails until you do.
4. If nginx has an equivalent directive, map it in `config/import.ail` and
   add a row to `docs/nginx-import.md`.

## Rules for every change

- **100% AIL.** No C, C++, Rust or assembly, and no linked C library.
- **AIL changes go upstream.** A missing standard library feature is built in
  a branch of [kksimp/ail](https://github.com/kksimp/ail) and proposed there;
  a language, compiler or runtime change is an issue there. Allium never
  patches AIL.
- **Tests pass.** `tools/test.sh` is green before a pull request is opened.
- **Docs in the same pull request.** A change that alters behaviour updates
  the README, `docs/`, `docs/cli.md` and `docs/config.md` as needed, so the
  documentation always describes `main`.
- **Benchmarks for speed.** A change that can affect speed runs the rows it
  touches (`bench/run.sh --rows ...`) and reports the before and after.
- **Errors point at the cause.** Every configuration error names the file,
  line and column, and suggests a fix where one is likely.
- **Plain claims.** The docs say "fast and efficient" and quote measured
  numbers; they never claim parity with C.
- Pull requests go to `main`; the maintainer merges them.
