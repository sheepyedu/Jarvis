"""Experimental single-user, loopback-only text evaluation."""

import argparse
import hmac
import json
import secrets
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from .engine import DEFAULT_MODELS, Engine, InputError

BASE = Path(__file__).resolve().parent
RES = {
    "/": ("index.html", "text/html"),
    "/app.css": ("app.css", "text/css"),
    "/app.js": ("app.js", "text/javascript"),
    "/batch.js": ("batch.js", "text/javascript"),
}


class LocalHandler(BaseHTTPRequestHandler):
    server_version = "Local"
    sys_version = ""

    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(20)

    def send(self, status, data=b"", mime="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store, max-age=0")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
        )
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get("Host") != self.server.host:
            return self.send(403)
        if self.path not in RES:
            return self.send(404)
        path, mime = RES[self.path]
        self.send(200, (BASE / path).read_bytes(), mime)

    def do_POST(self):
        if (
            self.path != "/api"
            or self.headers.get("Host") != self.server.host
            or self.headers.get("Origin") != "http://" + self.server.host
            or self.headers.get_content_type() != "application/json"
            or self.headers.get("Transfer-Encoding")
            or not hmac.compare_digest(
                self.headers.get("X-Local-Session", "").encode(),
                self.server.secret.encode(),
            )
        ):
            return self.send(403)
        try:
            size = int(self.headers.get("Content-Length", "-1"))
            if size < 1 or size > 800000:
                return self.send(413)
            request = json.loads(self.rfile.read(size).decode("utf-8"))
            if isinstance(request, dict) and request.get("action") == "exit":
                self.send(200, b"{}")
                self.server.shutdown()
                return
            if self.server.memory is None:
                response = self.server.engine.call(request)
            else:
                response = self.server.memory.call(self.server.engine, request)
            data = json.dumps(response, allow_nan=False, separators=(",", ":")).encode()
        except InputError as e:
            return self.send(400, json.dumps({"error": str(e)}).encode())
        except (ValueError, TypeError, RecursionError):
            return self.send(400, b'{"error":"Invalid input"}')
        except Exception:  # noqa: BLE001 — Never echo model errors or input.
            return self.send(500, b'{"error":"Local processing failed"}')
        self.send(200, data)


class LocalServer(ThreadingHTTPServer):
    allow_reuse_address = False

    def handle_error(self, *args):
        pass  # no request content or tracebacks

    def __init__(self, engine, memory=None):
        super().__init__(("127.0.0.1", 0), LocalHandler)
        self.host = "127.0.0.1:" + str(self.server_port)
        self.secret = secrets.token_urlsafe(32)
        self.engine = engine
        self.memory = memory

    def service_actions(self):
        super().service_actions()
        if self.memory is not None:
            self.memory.expire()

    def server_close(self):
        if getattr(self, "memory", None) is not None:
            self.memory.close()
        super().server_close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--no-browser", action="store_true")
    parser.add_argument("--models", type=Path, default=DEFAULT_MODELS)
    parser.add_argument(
        "--review-memory", action="store_true",
        help="Enable exact-match review hints and optional macOS Keychain storage",
    )
    args = parser.parse_args()
    memory = None
    if args.review_memory:
        try:
            from .review_memory import ReviewMemory
            from .review_store import ReviewStore

            memory = ReviewMemory(ReviewStore.local())
        except (ImportError, OSError):
            parser.exit(1, "Review memory requires macOS and requirements-memory.txt.\n")
    print("Loading two local models ...", flush=True)
    try:
        engine = Engine(args.models)
    except (OSError, RuntimeError, ValueError):
        parser.exit(
            1,
            "Missing or incompatible assets. See prepare_models.py or pass --models.\n",
        )

    try:
        with LocalServer(engine, memory) as server:
            url = "http://" + server.host + "/#" + server.secret
            print("Press Ctrl+C to stop.", flush=True)
            if args.no_browser:
                print(
                    "Open locally. Do not share this session link.\n" + url, flush=True
                )
            else:
                Thread(target=webbrowser.open, args=(url,), daemon=True).start()
            try:
                server.serve_forever(poll_interval=0.25)
            except KeyboardInterrupt:
                pass
    finally:
        engine.close()


if __name__ == "__main__":
    main()
