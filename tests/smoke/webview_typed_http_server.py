#!/usr/bin/env python3
import argparse
import http.server
import json
import time


ALLOWED_PAGE = """<!doctype html>
<html><head><meta charset="utf-8"><title>NaxUI allowed navigation</title></head>
<body style="background:#064e3b;color:#d1fae5;font:20px sans-serif;padding:32px">
<h1>Allowed navigation loaded</h1>
<p>http origin delivered this page through the typed navigation policy.</p>
<script>
window.naxui.post("typed-navigation-loaded=" + location.origin + location.pathname);
</script>
</body></html>
"""


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format_string, *args):
        pass

    def send_bytes(self, body, content_type="application/octet-stream"):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/allowed.html":
            self.send_bytes(ALLOWED_PAGE.encode("utf-8"),
                            "text/html; charset=utf-8")
            return
        if path == "/ok.bin":
            self.send_bytes(b"ok-download\n")
            return
        if path == "/large.bin":
            self.send_bytes(b"L" * (3 * 1024 * 1024))
            return
        if path == "/slow.bin":
            size = 512 * 1024
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            time.sleep(0.25)
            try:
                for _ in range(size // 4096):
                    self.wfile.write(b"S" * 4096)
                    self.wfile.flush()
                    time.sleep(0.05)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port-file", required=True)
    args = parser.parse_args()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(args.port_file, "w", encoding="utf-8") as port_file:
        json.dump({"port": server.server_port}, port_file)
    server.serve_forever()


if __name__ == "__main__":
    main()
