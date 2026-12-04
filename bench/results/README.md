# Benchmark results

One directory per measurement, named `DATE-LABEL`, written by `bench/run.sh`:

- `summary.md`: the table for each row (medians, spread, p99, errors, leader).
- `meta.txt`: the host, the core split, the run counts and every tool version.
- `rowN/TOOL/`: the raw output of each run (`runI.txt`), the response headers
  the harness checked, the image digest, and `status.txt`.

Only measurements made on the designer's machines with the full run counts
are committed here. [docs/benchmarks.md](../../docs/benchmarks.md) explains the method.
