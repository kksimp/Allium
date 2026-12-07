# Examples

Five complete `allium.conf` files, one for each reference site of the v1
acceptance suite. Each does what the nginx configuration of the same name in
[tests/nginx/](../tests/nginx/) does, written the way you would write it for
Allium from the start rather than converted line by line.

| File | The site |
|---|---|
| [1-static-https.conf](1-static-https.conf) | a static site over HTTPS with automatic certificates, a `www` redirect, HSTS, compression and long-lived caching for assets |
| [2-spa-api.conf](2-spa-api.conf) | a single-page app with an `index.html` fallback, cached build assets, and an API proxied under `/api/` |
| [3-proxy-balance-ws.conf](3-proxy-balance-ws.conf) | a load balancer: least connections with weights, passive health checks, a backup backend, retries and WebSockets |
| [4-php-fpm.conf](4-php-fpm.conf) | a PHP site through PHP-FPM, with a front controller for pretty URLs |
| [5-stream-ratelimit.conf](5-stream-ratelimit.conf) | a rate-limited API, a TLS-terminating TCP proxy for PostgreSQL, and a UDP relay for DNS |

The acceptance suite ([tests/nginx/run.sh](../tests/nginx/run.sh)) serves
every file here and sends it the same requests as nginx gets for the original,
so the examples stay correct as Allium changes. What `allium import` makes of
the nginx originals is in [testdata/](../testdata/) (`nginx-*.golden`); compare
the two to see where Allium needs less said.

To try one, check it, then run it (the paths and backends are the ones the
nginx original uses, so change them to yours):

```sh
allium check examples/2-spa-api.conf
allium run examples/2-spa-api.conf
```
