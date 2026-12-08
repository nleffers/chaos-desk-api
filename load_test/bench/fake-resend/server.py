# A stand-in for Resend's API on the load-test bench (api#88). The app's mail goes here instead of
# to Resend (RESEND_BASE_URL), so the bench never sends a real email.
#
# POST /emails answers like Resend does, with a JSON id, after DELAY_SECONDS: a stand-in for
# Resend's own response time (unverified), so the jobs sending replies cost about what they will.
# Nothing about the email is kept or logged. GET /count says how many arrived.
import json
import os
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DELAY_SECONDS = float(os.environ.get("DELAY_SECONDS", "0.15"))
received = 0
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global received
        # Read and discard: the email itself is never kept.
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path != "/emails":
            self.answer(404, {"statusCode": 404, "name": "not_found", "message": "Not found"})
            return
        time.sleep(DELAY_SECONDS)
        with lock:
            received += 1
        self.answer(200, {"id": str(uuid.uuid4())})

    def do_GET(self):
        if self.path == "/count":
            with lock:
                self.answer(200, {"emails": received})
        else:
            self.answer(404, {"statusCode": 404, "name": "not_found", "message": "Not found"})

    # The resend gem needs JSON with this content type: it parses the body into a hash.
    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        pass


ThreadingHTTPServer(("", 8025), Handler).serve_forever()
