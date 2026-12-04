# The `allium` command

```
allium COMMAND [OPTIONS] [FILE]
```

| Command | What it does |
|---|---|
| `allium run [FILE]` | Checks the configuration, then serves it. *Serving arrives with milestone M2; until then `run` checks the file and exits with code 3.* |
| `allium check [FILE]` | Checks the configuration and exits. Prints `ok FILE: N settings`, or the first error. |
| `allium version` | Prints the Allium version and the AIL commit it was built with. |

`FILE` is the configuration file, `allium.conf` in the current directory by
default. `-c FILE` (or `--config FILE`) names it the way nginx's `-c` does; a
file named directly wins over `-c`.

Options:

- `check -q`, `check --quiet`: print nothing when the configuration is valid.
- `-h`, `--help`: the commands, or one command's options (`allium check --help`).
- `-V`, `--version`: the same as `allium version`.

## Errors

An error names the file, line and column, then what is wrong:

```
allium.conf:9:5: unknown setting "balence"; did you mean "balance"?
```

A problem with the whole file has no line: `allium.conf: can't read the file: it does not exist`.

## Exit codes

Scripts and agents can rely on these:

| Code | Meaning |
|---|---|
| 0 | Done. |
| 1 | The configuration is invalid or can't be read. |
| 2 | The command line is wrong (unknown command or option). |
| 3 | The command is valid but not built yet; the message names the milestone. |
