#!/usr/bin/env python3
"""Serves the latest ib_tests.prom file at http://<host>:9105/metrics for Prometheus."""
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PROM_FILE = os.environ.get("PROM_FILE", "/var/lib/ib-tests/ib_tests.prom")
PORT = int(os.environ.get("EXPORTER_PORT", "9105"))


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?")[0] != "/metrics":
            self.send_response(404)
            self.end_headers()
            return
        try:
            with open(PROM_FILE, "rb") as f:
                body = f.read()
        except FileNotFoundError:
            body = b"# no test run yet\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
