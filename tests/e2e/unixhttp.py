"""A small HTTP server on a Unix socket, for the e2e tests: it answers
GET /containers/json as the Docker Engine API does (one container, with
the labels given), and any other path with a JSON line naming the path.

    python3 tests/e2e/unixhttp.py SOCKET HOST BACKEND_PORT
"""
import http.server
import json
import os
import socketserver
import sys

sock, host, port = sys.argv[1], sys.argv[2], sys.argv[3]


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        if self.path.startswith("/containers/json"):
            body = json.dumps([{
                "Names": ["/sock"],
                "State": "running",
                "Labels": {"allium.host": host, "allium.port": port},
                "NetworkSettings": {"Networks": {"lo": {"IPAddress": "127.0.0.1"}}},
            }])
        else:
            body = json.dumps({"name": "unix", "path": self.path, "host": self.headers.get("host", "")})
        data = body.encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass

    def address_string(self):
        return "unix"


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    # A health check may close before reading the whole reply.
    def handle_error(self, request, client_address):
        pass

    daemon_threads = True


if os.path.exists(sock):
    os.remove(sock)
Server(sock, Handler).serve_forever()
