# Automatic HTTPS

Allium gets and renews TLS certificates on its own, the way Caddy and Traefik
do (v1 spec, section 3.4). This page explains how that works today and where
the pieces live. `allium run` gets certificates for every site that uses
automatic HTTPS, answers the HTTP-01 challenge on port 80, and loads new
certificates into its TLS listeners without closing them. Wildcard names,
which need DNS-01, are not served yet.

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
back-off, the state file, and the locks. The protocol is tested in AIL
against Pebble, Let's Encrypt's test CA (`tools/acme-interop/run.sh` in the
AIL repository). Nothing in Allium's tests contacts a real CA. Never point a
test at Let's Encrypt's production directory; use its staging directory
(`std.net.acme.LETS_ENCRYPT_STAGING`) or Pebble.

## What's next

- TLS-ALPN-01 from the TLS listener, for hosts where port 80 is closed.
- DNS-01 providers for wildcard certificates.
- On-demand certificates guarded by an `ask` endpoint, a local CA for
  `localhost` and internal names (`tls internal`), and a key-value store for
  clusters.
