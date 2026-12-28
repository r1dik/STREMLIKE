"""The guest's way to the server: slower, and with its own copy of the videos
(the second pretend addon, whose downloads can be held up)."""
import http.client, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def any(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else None
        if "chunked" in (self.headers.get("Transfer-Encoding") or ""):
            body = b""
            while size := int(self.rfile.readline().split(b";")[0], 16):
                body += self.rfile.read(size)
                self.rfile.readline()
            self.rfile.readline()
        time.sleep(0.15)
        c = http.client.HTTPConnection("127.0.0.1", 8099, timeout=60)
        c.request(self.command, self.path, body, {k: v for k, v in self.headers.items() if k.lower() not in ("host", "accept-encoding", "connection", "transfer-encoding", "content-length")})
        r = c.getresponse()
        data = r.read()
        if self.path.startswith("/party"):
            data = data.replace(b"127.0.0.1:7001", b"127.0.0.1:7002")
        time.sleep(0.1)
        self.send_response(r.status)
        self.send_header("Content-Type", r.getheader("Content-Type") or "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = any


ThreadingHTTPServer(("127.0.0.1", 8100), H).serve_forever()
