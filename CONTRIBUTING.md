# Contributing

[docs/development.md](docs/development.md) explains how to build Allium, run
its tests and find your way around the code, and lists the rules every change
follows. In short:

- Allium is 100% AIL. A missing AIL standard library feature is built and
  proposed to [kksimp/ail](https://github.com/kksimp/ail); a language,
  compiler or runtime change is an issue there. Allium never patches AIL
  locally.
- `tools/test.sh` passes before a pull request is opened.
- A change that alters behaviour updates the documentation in the same pull
  request.
- A change that can affect speed runs the benchmark rows it touches
  ([docs/benchmarks.md](docs/benchmarks.md)).
