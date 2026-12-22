#!/usr/bin/env python3
"""Serves the remote control test page on the home network, for one short test.

    serve.py CONFIG.json REPORTS.jsonl HOST PORT

CONFIG.json holds {"ticket", "device", "tokens": {"routes", "control"}} and must be mode 0600. The
page carries the tokens over plain HTTP, so it lives under a random path, make both clients for the
test alone and revoke them after it. Prints the page's address, then one line per saved report.
"""
import http.server, json, os, secrets, sys
from pathlib import Path

WEB = Path(__file__).resolve().parent / "web"
FILES = {
    "": ("control.html", "text/html; charset=utf-8"),
    "control.js": ("control.js", "text/javascript"),
    "iroh_safari_test.js": ("iroh_safari_test.js", "text/javascript"),
    "iroh_safari_test_bg.wasm": ("iroh_safari_test_bg.wasm", "application/wasm"),
}


def handler(config, reports, prefix):
    class Handler(http.server.BaseHTTPRequestHandler):
        def name(self):
            path = self.path.split("?", 1)[0]
            return path[len(prefix):] if path.startswith(prefix) else None

        def answer(self, status, body=b"", kind="text/plain"):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            name = self.name()
            if name == "ping": self.answer(200, b"ok")
            elif name == "config.json": self.answer(200, config, "application/json")
            elif name in FILES:
                file, kind = FILES[name]
                self.answer(200, (WEB / file).read_bytes(), kind)
            else: self.answer(404)

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            if self.name() != "report" or not 0 < length <= 65536: return self.answer(404)
            try: report = json.loads(self.rfile.read(length))
            except ValueError: return self.answer(400)
            with open(reports, "a") as out: out.write(json.dumps(report) + "\n")
            print("report saved, ok =", report.get("ok") if isinstance(report, dict) else None, flush=True)
            self.answer(200, b"ok")

        def log_message(self, *args): pass  # The path is private.
    return Handler


def main():
    config, reports, host, port = sys.argv[1:]
    if os.stat(config).st_mode & 0o077: sys.exit("the config holds tokens: chmod 600 it")
    os.umask(0o077)
    prefix = f"/{secrets.token_urlsafe(9)}/"
    server = http.server.ThreadingHTTPServer((host, int(port)), handler(Path(config).read_bytes(), reports, prefix))
    print(f"http://{host}:{port}{prefix}", flush=True)
    server.serve_forever()


if __name__ == "__main__": main()
