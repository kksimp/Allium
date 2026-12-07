# Automatic HTTPS

Allium gets and renews TLS certificates on its own, the way Caddy and Traefik
do (v1 spec, section 3.4). This page explains how that works today and where
the pieces live. `allium run` gets certificates for every site that uses
automatic HTTPS, answers the HTTP-01 challenge on port 80, and loads new
certificates into its TLS listeners without closing them. Wildcard names
get theirs through DNS-01, with the site's DNS provider, and `localhost`,
IP addresses and internal names get theirs from a local CA.

> **Unaudited.** The ACME, signing and certificate code (Allium's and AIL's)
> has had no outside security review. See [SECURITY.md](../SECURITY.md).

## How it works

1. **The protocol** is AIL's standard module `std.net.acme`, an ACME client
   (RFC 8555) that Allium contributes upstream. It talks to Let's Encrypt,
   ZeroSSL or any ACME CA, proves control of each name with the HTTP-01,
   DNS-01 or TLS-ALPN-01 challenge, and asks the CA when to renew (ACME
   Renewal Information, RFC 9773). Its reference is AIL's
   `docs/spec/std-net-acme.md`.
2. **The decisions** are Allium's `acme` module. For each certificate it keeps
   a small state file and answers one question: obtain, renew, wait, or back
   off after a failure.
3. **The storage** is a plain directory, or a Redis, Consul or etcd key-value
   store, so several Allium nodes can share certificates, with a lock per
   certificate.

`acme.ensure(store, issuer, names, solver, now)` ties them together. Call it
for each certificate; it does nothing while the certificate is fresh, and
otherwise takes the lock, gets a new certificate, stores it and records when
to renew.

## In the running server

- A site named by a domain, with no `tls` line of its own, gets a
  certificate from `acme_ca` (Let's Encrypt by default), registered with
  `email` when it is set. Certificates are kept under `storage`, or else
  `$XDG_DATA_HOME/allium`, `~/.local/share/allium`, or `./allium-data`.
- Each certificate is checked at start and then every hour. The CA's
  HTTP-01 request (`/.well-known/acme-challenge/...`) is answered on port 80
  before any site's routes, so the redirect to HTTPS can't get in its way.
- On the very first start there is no certificate yet, so the HTTPS port
  opens as soon as one arrives (checked every minute), and Allium prints
  `allium: serving port 443` when it does. Port 80 serves from the start.
- A renewed certificate replaces the old one on the open listener; new
  connections get it at once, and open ones are not touched.
- A reload or a configuration provider that adds a name starts its
  certificate within seconds, without a restart. When the name joins an
  existing certificate (a site that gains an address), the certificate is
  ordered again with every name, since a stored certificate that lacks one
  can't be renewed in place.

## Wildcard certificates (DNS-01)

```
*.example.com, example.com
    tls
        dns rfc2136 ns1.example.com key allium-acme secret env.TSIG_SECRET
    proxy -> app:8080
```

Only the DNS-01 challenge can prove control of a wildcard name, so a
wildcard site needs a `dns` line in its `tls` block; `allium run` refuses one
without it. With a provider set, every name of the site's certificate is
proved through DNS: Allium adds the TXT record `_acme-challenge.NAME`, waits
until the zone's name servers answer it (up to five minutes), lets the CA
check it, and removes it again.

| Provider | Written as | How |
|---|---|---|
| Cloudflare | `dns cloudflare TOKEN` | the Cloudflare API, with an API token that may edit the zone's DNS (Zone, DNS, Edit) |
| RFC 2136 | `dns rfc2136 SERVER [key NAME] [secret BASE64] [algorithm A]` | dynamic updates sent to the zone's primary server over TCP, signed with TSIG (`hmac-sha256` by default, or `hmac-sha384`, `hmac-sha512`): BIND, Knot, PowerDNS and Windows DNS all accept them |
| deSEC | `dns desec TOKEN` | the deSEC API, with an API token of the account that owns the domain |
| DigitalOcean | `dns digitalocean TOKEN` | the DigitalOcean API, with a personal access token that may update the domain's records |
| Route 53 | `dns route53 KEY_ID SECRET [zone ZONE_ID]` | the Amazon Route 53 API, signed with Signature Version 4, with an access key allowed `route53:ListHostedZonesByName`, `ListResourceRecordSets`, `ChangeResourceRecordSets` and `GetChange` |
| Any other host | `dns exec COMMAND` | a program of your own, run as `COMMAND present NAME VALUE` and later `COMMAND cleanup NAME VALUE` |

Write secrets as `env.NAME` so they stay out of the file. For RFC 2136 the
zone is found from the server's SOA records, the server's reply to a signed
update must be signed with the same key, and the propagation check asks the
server itself. For Cloudflare the zone is the longest suffix of the name that
the token can see, and the check asks the zone's name servers, found through
the resolver in `/etc/resolv.conf`.

For DigitalOcean the domain is the longest suffix of the name that the
account has, and each challenge value is a record of its own with a TTL of 30
seconds. For deSEC the domain is the one of the account that owns the name, and new
record sets get deSEC's smallest TTL, 3600 seconds; when deSEC asks Allium to
slow down (HTTP 429), it waits as long as deSEC says, up to a minute, and
tries again. For Route 53 the hosted zone is the public zone whose name is
the longest suffix of the record's, unless `zone` names it; Allium waits
until Route 53 reports the change in sync on all of its servers, then asks
the zone's name servers as for Cloudflare. deSEC and Route 53 keep one record
set per name, so Allium adds the challenge value to the values already there
and takes only that value out again. That way a wildcard and its base name,
which share the record `_acme-challenge.example.com`, are proved one after
the other without disturbing each other.

`dns exec` covers every other DNS host. Allium runs the program directly,
with no shell, so `COMMAND` is a path or a program on `PATH`, not a command
line. NAME is the full record name with no final dot
(`_acme-challenge.example.com`) and VALUE the TXT value. Exit status 0 means
done; any other status fails the challenge, with the program's standard
error in the log. A run may take up to five minutes. After `present`, Allium
also waits until the zone's name servers answer the record, when it can find
them through the resolver. A hook for a host with an HTTP API can be a few
lines of shell:

```sh
#!/bin/sh
# /usr/local/bin/dns-hook present|cleanup NAME VALUE
case "$1" in
    present) curl -fsS -X POST "https://dns.example.net/txt?name=$2&value=$3" ;;
    cleanup) curl -fsS -X DELETE "https://dns.example.net/txt?name=$2&value=$3" ;;
esac
```

The DNS client is AIL's standard module `std.net.dns` (queries, RFC 2136
updates and TSIG), contributed with Allium.

## TLS-ALPN-01 (port 443 only)

HTTP-01, the default, needs port 80. Where only port 443 is open, a site can
ask for the TLS-ALPN-01 challenge instead (RFC 8737):

```
example.com
    tls
        challenge tls-alpn-01
```

The CA then connects to port 443 asking for the `acme-tls/1` protocol, and
Allium answers that handshake alone with a challenge certificate; every other
client keeps getting the real one. Until the first certificate arrives, the
port opens with a stand-in from the local CA, so the CA has something to
connect to. Wildcard names still need DNS-01.

## The local CA (`tls internal`)

No public CA can prove `localhost`, an IP address, or a name like
`nas.home.arpa`, so HTTPS sites named that way get their certificates from a
certificate authority that Allium keeps itself. So does any site with
`tls internal`, whatever its name:

```
https://localhost:8443, https://127.0.0.1:8443
    respond "hello"

intranet.example.com
    tls internal
    proxy -> 10.0.0.5:8080
```

The names that go to the local CA without `tls internal` are `localhost` and
`*.localhost`, IP addresses, names of one label (`nas`), and names under
`.local`, `.internal` and `.home.arpa`.

- The first time it is needed, Allium makes the root (a P-256 key and a
  certificate valid for ten years) under `ROOT/pki/local/` and prints its
  path.
- Each server certificate lives seven days and is signed again when less
  than two days are left, so a leaked key is useful only briefly.
- Browsers and tools trust these certificates once `ROOT/pki/local/root.crt`
  is added to their trust store. `sudo allium trust` does that with the
  system's own tool: `security add-trusted-cert` on macOS, `certutil` on
  Windows, `update-ca-certificates` on Debian, Ubuntu and Alpine, and
  `trust anchor` on Fedora, RHEL, Arch and SUSE (`--dry-run` prints the
  commands; `--remove` undoes it). Firefox keeps its own store on Linux, and
  curl can take the file with `--cacert`. Allium never changes the trust
  store unless you run that command.

The root key never leaves the storage directory. Keep it as private as the
other keys there: anyone with it can make certificates your machines trust.

## On-demand certificates

When the names aren't known in advance, such as customer domains pointed at
a hosting service, `on_demand on` gets each name its certificate at its
first handshake:

```
:443
    tls
        on_demand on
        ask http://127.0.0.1:5555/allowed
    proxy -> 127.0.0.1:8080
```

1. A client connects with a name (SNI) that no certificate covers yet.
   Allium holds the handshake for up to 20 seconds.
2. Allium asks the `ask` URL with the name added: `GET
   http://127.0.0.1:5555/allowed?domain=shop.example.com`. A `2xx` answer
   allows it; anything else, or no answer within 5 seconds, refuses it.
3. An allowed name gets a certificate of its own (ACME, as for any site,
   or the local CA with `tls internal`), which is stored, loaded into the
   listener and used for the handshake that was waiting. Later handshakes
   use it at once, and it renews like the others.

A refused name, or one whose certificate could not be got, is not tried
again for a minute. Its handshake waits out the 20 seconds and then goes
on with the port's other certificate, which the client won't accept. Only names the site answers
are considered: a site for any host (`:443`), a wildcard site
(`*.example.com`), or an exact name. Names must be plain DNS names in lower
case.

`ask` is required unless the certificates come from the local CA, because
without it anyone who points a name at your server makes Allium request a
certificate for it, and public CAs limit how many you may get. The `ask`
URL may be a Unix socket (`unix:/run/app.sock/allowed`).

## When certificates renew

- If the CA gives a renewal window (ARI), Allium picks a random time inside
  it, once per certificate, so a fleet doesn't renew all at once.
- Otherwise it renews when a third of the certificate's lifetime is left
  (30 days before expiry for a 90-day certificate).
- A renewal names the certificate it replaces, so the CA can tell a renewal
  from a new request.

## When something fails

Each failure is counted and the next attempt waits: 1, 2, 5, 10, 20 and 30
minutes, then 1, 2, 4, 8 and 12 hours, then once a day. A CA's `Retry-After`
is never cut short. The error is kept in the state file, so `allium` and the
admin API can show why a certificate is not renewing. The existing
certificate keeps being served until a new one arrives.

Allium checks the ACME server's certificate against the system's trusted
roots. A minimal container image (`scratch`, distroless, or Alpine without
the `ca-certificates` package) has none, and every order then fails with
"no trusted root certificates". Install the package in the image, or mount
the host's roots (`/etc/ssl/certs`) into the container.

## The storage directory

```
ROOT/accounts/ISSUER/ACCOUNT/account.key   the ACME account key (P-256, PEM)
ROOT/accounts/ISSUER/ACCOUNT/account.json  the account URL and contacts
ROOT/certs/ISSUER/NAME/cert.pem            the certificate chain, leaf first
ROOT/certs/ISSUER/NAME/key.pem             the certificate's private key
ROOT/certs/ISSUER/NAME/state.json          renewal state
ROOT/locks/NAME.lock/                      held while one node renews NAME
ROOT/pki/local/root.crt, root.key          the local CA's root
ROOT/pki/local/certs/NAME.crt, NAME.key    a certificate it signed (root after it)
```

`ISSUER` is the CA directory's host and path, `ACCOUNT` the first contact
address (or `default`), and `NAME` the certificate's first name, with `*`
written `wildcard_`. Every file is written under a temporary name and renamed
into place, so no reader ever sees half a file, and a key is always written
before the chain that uses it. A lock left by a node that died is broken after
ten minutes.

Keep `ROOT` private: it holds private keys. Back it up if you want to keep
the same account across machines.

## Sharing certificates across a cluster

Nodes behind one load balancer should share their certificates, so that one
node gets each certificate and the others serve it, instead of every node
asking the CA. A shared directory (NFS, a mounted volume) does that as it
is. Where nodes share no disk, keep the certificates in a key-value store:

```
global
    storage redis redis://:secret@10.0.0.5:6379/1
```

`storage consul http://127.0.0.1:8500` and `storage etcd
http://127.0.0.1:2379` (etcd's v3 JSON gateway) work the same way. The
paths of the storage directory above become keys under the prefix `allium`
(`prefix edge/allium` changes it): `allium/certs/ISSUER/NAME/cert.pem` and
so on. A lock is a key set only when absent (Redis `SET NX`, a Consul
check-and-set, an etcd transaction), so one node at a time renews a
certificate; a lock left by a node that died is broken after ten minutes.
A certificate another node stores is picked up at the next hourly check,
or at once on a reload.

Only the ACME certificates, accounts and locks go to the store. The local
CA (`tls internal`) and the admin API's config history stay on each node's
disk, under `$XDG_DATA_HOME/allium` or the defaults above. Keep the store
private: it holds private keys.

## Testing

`tools/test.sh` runs the unit tests of the `acme` module: renewal timing,
back-off, the state file, and the locks. `tests/acme/run.sh` gets a wildcard
certificate end to end: Allium against Pebble, answering DNS-01 with signed
RFC 2136 updates to a small DNS server built on dnspython, and a second
certificate through TLS-ALPN-01, then serving HTTPS with both, and a third name added by a reload. The Cloudflare, deSEC, DigitalOcean and Route 53 providers are
covered by unit tests only, since checking them for real needs an account;
the Route 53 signature is checked against AWS's own Signature Version 4 test
vector, and the `exec` provider by running a hook script. The protocol is tested in AIL
against Pebble, Let's Encrypt's test CA (`tools/acme-interop/run.sh` in the
AIL repository). Nothing in Allium's tests contacts a real CA. Never point a
test at Let's Encrypt's production directory; use its staging directory
(`std.net.acme.LETS_ENCRYPT_STAGING`) or Pebble.

## What's next

- More DNS providers, such as Google Cloud DNS (which needs RSA signing in
  AIL) and Hetzner;
  until then, `dns exec` reaches them.
