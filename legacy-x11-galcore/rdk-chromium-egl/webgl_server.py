#!/usr/bin/env python3
"""Serves webgl-test.html and collects the one POSTed benchmark report.

Run from the directory containing webgl-test.html:
    python3 webgl_server.py
Serves on 127.0.0.1:8123, writes the result to /tmp/webgl-report.json and
exits once it arrives.
"""
import json
import os
import sys
from http.server import HTTPServer, SimpleHTTPRequestHandler

RESULT = "/tmp/webgl-report.json"


class Handler(SimpleHTTPRequestHandler):
    got_it = False

    def do_POST(self):
        if self.path != "/report":
            self.send_error(404)
            return
        n = int(self.headers.get("Content-Length", 0))
        data = self.rfile.read(n)
        with open(RESULT, "wb") as f:
            f.write(data)
        Handler.got_it = True
        self.send_response(204)
        self.end_headers()

    def log_message(self, fmt, *args):
        pass


srv = HTTPServer(("127.0.0.1", 8123), Handler)
srv.timeout = 1.0
while not Handler.got_it:
    srv.handle_request()
with open(RESULT) as f:
    print(json.dumps(json.load(f), indent=1))
