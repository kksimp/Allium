# Settings every nginx row shares: nginx's own tuning guidance for a
# benchmark (workers per core, no access log, sendfile, long keep-alive).
access_log off;
sendfile on;
tcp_nopush on;
tcp_nodelay on;
keepalive_requests 1000000;
keepalive_timeout 300s;
open_file_cache max=100 inactive=300s;
open_file_cache_valid 300s;
default_type application/octet-stream;
