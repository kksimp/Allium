# The `allium` command

```
allium COMMAND [OPTIONS] [FILE]
```

| Command | What it does |
|---|---|
| `allium run [FILE]` | Checks the configuration, then serves it until stopped: `SIGHUP` reloads the file, `SIGINT` or `SIGTERM` stops gracefully. See [serving.md](serving.md). |
| `allium check [FILE]` | Checks the configuration and exits. Prints `ok FILE: 2 sites, 5 routes, 1 upstream`, or every problem in the file. |
| `allium fmt [FILE...]` | Rewrites configuration files in the standard layout. `--check` changes nothing and prints the files that need it. |
| `allium import NGINX_CONF` | Converts an nginx configuration to `allium.conf` on standard output (`-o FILE` to write a file), and lists what it could not convert. See [nginx-import.md](nginx-import.md). |
| `allium reload [FILE]` | Asks the server running `FILE` to load it again, through its admin API (`POST /reload`). The new configuration is checked first; on a problem the server keeps the old one and the command prints why (exit 1). |
| `allium stop [FILE]` | Asks the server running `FILE` to finish the requests in flight (up to `grace`) and stop, through its admin API (`POST /stop`). |
| `allium explain [FILE]` | Says in plain language what the configuration does, block by block. With `--url URL`, says which site and route a request takes, every setting in force for it, and what answers it. See [assistant.md](assistant.md). |
| `allium suggest GOAL...` | Proposes the settings that reach a goal described in words, such as `allium suggest rate limit the api`. With a configuration and no goal, reviews it for likely mistakes and improvements. Offline and rule-based. See [assistant.md](assistant.md). |
| `allium hash-password` | Reads a password on standard input and prints the hash for a line `USER:HASH` of an `auth basic` file. `--rounds N` sets the PBKDF2 rounds (20,000 by default). |
| `allium trust [FILE]` | Adds the local CA's root (the one behind `tls internal` and `localhost` certificates) to this machine's trust store, so browsers and tools accept those certificates; `--remove` takes it out. Needs administrator rights. See [automatic-https.md](automatic-https.md#the-local-ca-tls-internal). |
| `allium version` | Prints the Allium version and the AIL commit it was built with. |
| `allium build --with DIR [-o FILE]` | Builds an Allium binary with extensions compiled in: each `--with` names an extension directory or git URL. See [extensions.md](extensions.md). |
| `allium service systemd\|launchd [FILE]` | Prints a systemd unit or a launchd property list that runs this binary with `FILE` (`/etc/allium/allium.conf` by default). See [Running as a service](#running-as-a-service). |

`FILE` is the configuration file, `allium.conf` in the current directory by
default. `-c FILE` (or `--config FILE`) names it the way nginx's `-c` does; a
file named directly wins over `-c`.

`reload` and `stop` reach the server through the `admin` address in the
file's global block, with its `token_file` when there is one, so they work
the same on every platform. Without an admin API, send the process `SIGHUP`
or `SIGTERM` instead.

Options:

- `check -q`, `check --quiet`: print nothing when the configuration is valid.
- `fmt --check`: report the files that are not formatted (exit 5) instead of rewriting them.
- `import -o FILE`: write the result to `FILE`; `import --all`: also list the
  directives left out because Allium needs no setting for them.
- `explain --url URL`: explain one request instead of the whole file;
  `--method METHOD` (GET by default), `--header NAME:VALUE` (repeat it for
  more) and `--from IP` give what `when` routes and `allow` lines test.
- `suggest -c FILE`: the configuration to tailor suggestions to, or to
  review when no goal is given (`allium.conf` by default, when it exists).
- `service --bin PATH`: the binary the service runs, instead of this one.
- `trust --remove`: take the local CA's root out of the trust store again;
  `trust -n`, `trust --dry-run`: print the commands instead of running them.
- `build -w DIR`, `build --with DIR`: an extension to compile in (repeat it for more);
  `build -o FILE`: the binary to write (`allium` by default); `build --src DIR`:
  the Allium source to build (found from this binary by default); `build --ail PATH`:
  the AIL compiler (by default the one the source pins).
- `-h`, `--help`: the commands, or one command's options (`allium check --help`).
- `-V`, `--version`: the same as `allium version`.

## Running as a service

On Linux with systemd:

```
allium service systemd /etc/allium/allium.conf | sudo tee /etc/systemd/system/allium.service
sudo systemctl daemon-reload
sudo systemctl enable --now allium
```

The unit checks the file before each start, runs `allium run`, reloads with
`systemctl reload allium` (`SIGHUP`), and stops gracefully on `SIGTERM`.
Allium starts as root so it can bind ports below 1024; name a `user` in the
global block to give root up once the ports are open.

On macOS with launchd:

```
allium service launchd /etc/allium/allium.conf | sudo tee /Library/LaunchDaemons/us.voltare.allium.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/us.voltare.allium.plist
```

launchd starts it at boot and again if it exits with an error; its messages
go to `/var/log/allium.log`. `allium reload` and `allium stop` work as
usual. A Windows service is not built yet (it needs
[kksimp/ail#2258](https://github.com/kksimp/ail/issues/2258)).

## Errors

An error names the file, line and column, then what is wrong. `check` reports
every problem in the file, in line order, with a `hint:` line where it can
show how a setting is written:

```
allium.conf:9:5: unknown setting "balence"; did you mean "balance"?
allium.conf:12:11: "fortnight" is not a rate period; use s, min, hour or day
    hint: limit RATE per ip|key|host [burst NUMBER] [nodelay]  or  limit RATE per header NAME [burst NUMBER] [nodelay]
```

A problem with the whole file has no line: `allium.conf: can't read the file: it does not exist`.
The format and every setting are described in [config.md](config.md).

## Exit codes

Scripts and agents can rely on these:

| Code | Meaning |
|---|---|
| 0 | Done. |
| 1 | The configuration is invalid or can't be read. |
| 2 | The command line is wrong (unknown command or option). |
| 3 | The command is valid but not built yet; the message names the milestone. (`run` refuses a configuration that uses a setting not built yet with code 1, naming each line.) |
| 4 | `import` finished, but some directives could not be converted; each is listed, and marked in the output. |
| 5 | `fmt --check` found a file that is not formatted. |
| 6 | `suggest` has no suggestion for the goal given. |
