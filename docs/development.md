# Developing Allium

This page is for anyone changing Allium: how to build it, how to test it, how
the code is laid out, and the rules every change follows.

## Build and test

You need Linux or macOS (ARM64) with `git`, `bash` and `curl`. On Windows, use
WSL2 for the scripts.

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

`tools/test.sh cli` rebuilds and runs only the command-line tests.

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
cli/                  the command line (docs/cli.md)
config/               configuration: parser, model, validation (M1; a placeholder until then)
version/              the version and the AIL pin
tests/cli/            command-line tests, one file each
tools/
  ail.sh              sets up the pinned AIL toolchain
  test.sh             the test suite
  clitest/            runs tests/cli against a built binary
bench/
  run.sh              the benchmark harness (docs/benchmarks.md)
  versions.env        the exact version of every compared tool
  tools/TOOL/         each compared tool's configuration, per row
  images/             images built from source (H2O)
  report/             turns raw results into summary.md
  results/            committed results, one directory per run
docs/                 the documentation (docs/README.md)
```

Each later milestone adds its modules as directories, as listed in the v1
spec (section 5.2): `listen`, `http1`, `h2`, `h3`, `route`, `mw`, `files`,
`proxy`, `cache`, `acme`, `provider`, `admin` and `log`. Each module has its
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

## Rules for every change

- **100% AIL.** No C, C++, Rust or assembly, and no linked C library.
- **AIL changes go upstream.** A missing standard library feature is built in
  a branch of [kksimp/ail](https://github.com/kksimp/ail) and proposed there;
  a language, compiler or runtime change is an issue there. Allium never
  patches AIL.
- **Tests pass.** `tools/test.sh` is green before a pull request is opened.
- **Docs in the same pull request.** A change that alters behaviour updates
  the README, `docs/` and `docs/cli.md` as needed, so the documentation always
  describes `main`.
- **Benchmarks for speed.** A change that can affect speed runs the rows it
  touches (`bench/run.sh --rows ...`) and reports the before and after.
- **Errors point at the cause.** Every configuration error names the file,
  line and column, and suggests a fix where one is likely.
- **Plain claims.** The docs say "fast and efficient" and quote measured
  numbers; they never claim parity with C.
- Pull requests go to `main`; the maintainer merges them.
