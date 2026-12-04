# Row 9: cache hit for a 1 KB object. The origin's file is cacheable as is;
# the cache is warmed before timing.
vcl 4.1;

backend origin {
    .host = "127.0.0.1";
    .port = "9000";
}

sub vcl_backend_response {
    set beresp.ttl = 1h;
}
