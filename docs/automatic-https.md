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
3. **The storage** is a plain directory, so several Allium nodes can share
   certificates through any shared directory, with a lock per certificate.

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

Write secrets as `env.NAME` so they stay out of the file. For RFC 2136 the
zone is found from the server's SOA records, the server's reply to a signed
update must be signed with the same key, and the propagation check asks the
server itself. For Cloudflare the zone is the longest suffix of the name that
the token can see, and the check asks the zone's name servers, found through
the resolver in `/etc/resolv.conf`.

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
  is added to their trust store (for curl, `--cacert`). Allium doesn't change
  the system trust store by itself.

The root key never leaves the storage directory. Keep it as private as the
other keys there: anyone with it can make certificates your machines trust.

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

## Testing

`tools/test.sh` runs the unit tests of the `acme` module: renewal timing,
back-off, the state file, and the locks. `tests/acme/run.sh` gets a wildcard
certificate end to end: Allium against Pebble, answering DNS-01 with signed
RFC 2136 updates to a small DNS server built on dnspython, and a second
certificate through TLS-ALPN-01, then serving HTTPS with both, and a third name added by a reload. The Cloudflare provider is covered by unit tests only,
since checking it for real needs a Cloudflare account. The protocol is tested in AIL
against Pebble, Let's Encrypt's test CA (`tools/acme-interop/run.sh` in the
AIL repository). Nothing in Allium's tests contacts a real CA. Never point a
test at Let's Encrypt's production directory; use its staging directory
(`std.net.acme.LETS_ENCRYPT_STAGING`) or Pebble.

## What's next

- More DNS providers (Route 53, Google Cloud DNS, deSEC, and a command hook).
- On-demand certificates guarded by an `ask` endpoint. These wait on a hook
  in AIL's TLS server for names that match no certificate
  ([kksimp/ail#2277](https://github.com/kksimp/ail/issues/2277)).
- A key-value store for certificates shared by a cluster.
- A command that adds the local CA's root to the system trust store.
