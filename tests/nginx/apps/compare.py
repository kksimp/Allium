#!/usr/bin/env python3
"""Differential check of `allium import` on the patterns real application configurations use.

One nginx configuration (below) holds the patterns: certbot's host redirects, a server's proxy_set_header lines
inherited by its locations (and replaced by a location's own), `alias`, a WebSocket map under another name, a
named location after try_files, error pages on proxied replies, and Discourse's and GitLab's downloads:
X-Accel-Redirect to an internal location, a `set` constant, media types, and a location nested in `location /`.
It is served by nginx, and converted by `allium import` and served by Allium; both get the same requests, and
the status, the headers that matter and what the backend saw must agree. Run from the repository root:

    python3 tests/nginx/apps/compare.py --allium .build/allium [--nginx /opt/nginx/sbin/nginx]

Needs nginx 1.25.1 or later and python3. Ports 18180 to 18183 on 127.0.0.1 must be free (18183 stays closed: the backend that is down).
"""

import argparse
import http.client
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BACKEND = 18180
DEAD = 18183
PORTS = {"nginx": 18181, "allium": 18182}

CONFIG = """
worker_processes 1;
error_log {work}/{kind}-error.log;
pid {work}/{kind}.pid;
events {{ worker_connections 64; }}
http {{
    access_log off;
    map $http_upgrade $connection_upgrade_app {{
        default upgrade;
        ''      close;
    }}
    upstream app {{
        server 127.0.0.1:{backend};
        keepalive 8;
    }}

    # What certbot --nginx writes for the plain-HTTP side of a site.
    server {{
        if ($host = www.r.test) {{
            return 301 https://$host$request_uri;
        }}
        if ($host = r.test) {{
            return 301 https://$host$request_uri;
        }}
        listen 127.0.0.1:{port};
        server_name r.test www.r.test;
        return 404;
    }}

    server {{
        listen 127.0.0.1:{port};
        server_name app.test;
        root {work}/www;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;

        location / {{
            proxy_pass http://app;
        }}
        location /own/ {{
            proxy_pass http://app;
            proxy_set_header Host $host;
            proxy_set_header X-Own yes;
        }}
        location /ws/ {{
            proxy_pass http://app;
            proxy_http_version 1.1;
            proxy_set_header Host $host;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade_app;
        }}
        location /static/ {{
            alias {work}/assets/;
            expires 1h;
        }}
    }}

    # Mastodon's and gunicorn's shape: files first, then a named location;
    # error pages that nginx puts on a proxied reply only when it fails, or
    # with proxy_intercept_errors on.
    server {{
        listen 127.0.0.1:{port};
        server_name named.test;
        root {work}/www;
        error_page 404 500 502 503 504 /500.html;

        location / {{
            try_files $uri @app;
        }}
        location /down/ {{
            proxy_pass http://127.0.0.1:{dead};
        }}
        location /caught/ {{
            proxy_pass http://app;
            proxy_intercept_errors on;
        }}
        location @app {{
            proxy_set_header Host $host;
            proxy_pass http://app;
        }}
    }}

    # Discourse's and GitLab's shape: the application answers with
    # X-Accel-Redirect and nginx sends the file from an internal location.
    server {{
        listen 127.0.0.1:{port};
        server_name accel.test;
        set $files {work}/protected;
        root {work}/www;
        include {mime};
        types {{
            text/x-note note;
        }}

        location / {{
            proxy_pass http://app;
            location ~ \\.txt$ {{
                expires 1h;
            }}
        }}
        location /protected/ {{
            internal;
            alias $files/;
        }}
        location /plain/ {{
            alias {work}/assets/;
            default_type text/plain;
        }}
        location @pulled {{
            return 200 "pulled $uri";
        }}
    }}
}}
"""

# (host, path, what to compare): "status" always; "location" the Location header; "backend" the path and
# the headers the backend saw; "body" the response body.
REQUESTS = [
    ("r.test", "/a?b=1", ["location"]),
    ("www.r.test", "/", ["location"]),
    ("app.test", "/x?y=2", ["backend"]),
    ("app.test", "/own/z", ["backend"]),
    ("app.test", "/ws/chat", ["backend"]),
    ("app.test", "/static/a.txt", ["body", "cache-control"]),
    ("app.test", "/static/sub/b.txt", ["body"]),
    ("app.test", "/static/missing.txt", []),
    ("app.test", "/static/sub", ["location"]),
    ("named.test", "/file.txt", ["body"]),
    ("named.test", "/feed?page=2", ["backend"]),
    ("named.test", "/missing", ["body"]),
    ("named.test", "/down/x", ["body"]),
    ("named.test", "/caught/missing", ["body"]),
    ("accel.test", "/accel/file", ["body", "content-type", "content-disposition"]),
    ("accel.test", "/accel/note", ["body", "content-type"]),
    ("accel.test", "/accel/named", ["body"]),
    ("accel.test", "/accel/missing", []),
    ("accel.test", "/protected/doc.pdf", []),
    ("accel.test", "/file.txt", ["body", "cache-control"]),
    ("accel.test", "/plain/c.zzz", ["body", "content-type"]),
]

# What /accel/NAME answers with: the X-Accel-Redirect target and the Content-Type sent beside it.
ACCEL = {
    "file": ("/protected/doc.pdf", "application/pdf"),
    "note": ("/protected/a.note", None),
    "named": ("@pulled", None),
    "missing": ("/protected/gone.pdf", "application/pdf"),
}

# Request headers the backend reports. Allium always sends X-Forwarded-Proto, and nginx's Connection header
# depends on its HTTP version to the backend, so those two are left out.
SEEN = ["host", "x-real-ip", "x-own", "upgrade"]


class Backend(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        if self.path.startswith("/accel/"):
            to, ctype = ACCEL[self.path[len("/accel/"):]]
            self.send_response(200)
            self.send_header("X-Accel-Redirect", to)
            if ctype:
                self.send_header("Content-Type", ctype)
            self.send_header("Content-Disposition", 'attachment; filename="doc.pdf"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path.endswith("/missing"):
            body = b"backend 404\n"
            self.send_response(404)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        seen = {h: self.headers.get(h) for h in SEEN if self.headers.get(h) is not None}
        body = json.dumps({"path": self.path, "headers": seen}, sort_keys=True).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def wait_port(port, proc, log):
    end = time.time() + 15
    while time.time() < end:
        if proc.poll() is not None:
            sys.exit(f"server exited early; see {log}")
        try:
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
            c.request("GET", "/", headers={"Host": "app.test"})
            c.getresponse().read()
            return
        except OSError:
            time.sleep(0.1)
    sys.exit(f"server did not open port {port}; see {log}")


def ask(port, host, path, wants):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    c.request("GET", path, headers={"Host": host})
    r = c.getresponse()
    body = r.read()
    got = {"status": r.status}
    for w in wants:
        if w == "location":
            loc = r.getheader("Location") or ""
            # nginx makes a relative redirect absolute with its own host and port.
            got[w] = loc.replace(f"http://{host}:{port}", "")
        elif w == "backend":
            got[w] = json.loads(body) if r.status == 200 else None
        elif w == "body":
            got[w] = body.decode(errors="replace")
        else:
            got[w] = r.getheader(w)
    return got


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--allium", required=True)
    ap.add_argument("--nginx", default=shutil.which("nginx") or "nginx")
    a = ap.parse_args()
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
        os.environ.pop(k, None)
    work = tempfile.mkdtemp(prefix="allium-apps-")
    os.makedirs(f"{work}/assets/sub")
    os.makedirs(f"{work}/www")
    with open(f"{work}/www/file.txt", "w") as f:
        f.write("a file\n")
    with open(f"{work}/www/500.html", "w") as f:
        f.write("error page\n")
    with open(f"{work}/assets/a.txt", "w") as f:
        f.write("alias a\n")
    with open(f"{work}/assets/sub/b.txt", "w") as f:
        f.write("alias b\n")
    with open(f"{work}/assets/c.zzz", "w") as f:
        f.write("plain c\n")
    os.makedirs(f"{work}/protected")
    with open(f"{work}/protected/doc.pdf", "w") as f:
        f.write("protected pdf\n")
    with open(f"{work}/protected/a.note", "w") as f:
        f.write("a note\n")
    # nginx's own table of media types, which accel.test includes as nginx.conf does.
    mime = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(a.nginx))), "conf", "mime.types")
    if not os.path.exists(mime):
        sys.exit(f"no mime.types next to {a.nginx} (looked for {mime})")
    # nginx's workers may run as an unprivileged user: let them read the tree.
    for d, _, _ in os.walk(work):
        os.chmod(d, 0o755)
    srv = ThreadingHTTPServer(("127.0.0.1", BACKEND), Backend)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    procs = []
    answers = {}
    try:
        for kind, port in PORTS.items():
            conf = f"{work}/{kind}-nginx.conf"
            with open(conf, "w") as f:
                f.write(CONFIG.format(work=work, kind=kind, port=port, backend=BACKEND, dead=DEAD, mime=mime))
            log = f"{work}/{kind}.out"
            if kind == "nginx":
                args = [a.nginx, "-p", work, "-c", conf, "-g", "daemon off;"]
            else:
                out = f"{work}/allium.conf"
                imp = subprocess.run([a.allium, "import", conf, "-o", out], capture_output=True, text=True)
                if imp.returncode != 0:
                    sys.exit(f"allium import exit {imp.returncode}:\n{imp.stderr}")
                args = [a.allium, "run", out]
            p = subprocess.Popen(args, stdout=open(log, "w"), stderr=subprocess.STDOUT, start_new_session=True)
            procs.append(p)
            wait_port(port, p, log)
            answers[kind] = [ask(port, h, path, w) for h, path, w in REQUESTS]
    finally:
        for p in procs:
            p.terminate()
        srv.shutdown()
    fails = 0
    for (h, path, _), n, al in zip(REQUESTS, answers["nginx"], answers["allium"]):
        if n != al:
            fails += 1
            print(f"DIFF {h}{path}\n  nginx:  {n}\n  allium: {al}")
    if os.environ.get("SHOW"):
        for (h, path, _), n in zip(REQUESTS, answers["nginx"]):
            print(f"{h}{path}: {n}")
    print(f"apps compare: {len(REQUESTS) - fails} of {len(REQUESTS)} requests agree")
    if fails == 0:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
