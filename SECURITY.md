# Security

## Status

Allium is in development and is not ready to face the internet. It has had
**no independent security audit**. That includes its TLS, QUIC, ACME and
cryptography code and the AIL standard library code it relies on. Allium
relies on its own test suites, fuzzing of every parser, and reports from
users.

Allium is written in AIL, which is memory-safe, and links no C library, so
whole classes of bugs common in web servers (buffer overflows, use after free)
cannot occur in its code. Logic errors, protocol mistakes and denial of
service can.

## Reporting a problem

Report a vulnerability privately through GitHub: on the repository's
**Security** tab, choose **Report a vulnerability**. Please do not open a
public issue for it. Include the Allium commit, the configuration, and the
requests that show the problem.

A problem in AIL itself (the compiler, runtime or standard library) belongs to
[kksimp/ail](https://github.com/kksimp/ail); report it there the same way.
