"""checkout (team payments): a tiny stdlib HTTP service for the kind demo. No third-party packages.

GET /healthz  -> 200 ok
GET /metrics  -> Prometheus text format: http_requests_total and http_request_duration_seconds
GET /pay      -> {"status": "approved", "payment_id": n}   (the thing shop calls)
Every request is logged as one JSON line on stdout (collected by Alloy, shipped to Loki).
"""
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVICE = os.environ.get("SERVICE_NAME", "checkout")
TEAM = os.environ.get("TEAM", "payments")
BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0)
KNOWN_PATHS = ("/healthz", "/metrics", "/pay")


class Metrics:
    """Request counter and latency histogram. The path label is limited to known routes so a scanner cannot blow up cardinality."""

    def __init__(self, service, buckets=BUCKETS):
        self.service, self.buckets = service, buckets
        self.lock = threading.Lock()
        self.counts = {}   # (method, path, status) -> n
        self.hist = {}     # (method, path) -> [bucket counts..., +Inf count, sum]

    def observe(self, method, path, status, seconds):
        path = path if path in KNOWN_PATHS else "other"
        with self.lock:
            self.counts[(method, path, str(status))] = self.counts.get((method, path, str(status)), 0) + 1
            h = self.hist.setdefault((method, path), [0] * (len(self.buckets) + 1) + [0.0])
            for i, b in enumerate(self.buckets):
                if seconds <= b:
                    h[i] += 1
            h[len(self.buckets)] += 1
            h[-1] += seconds

    def render(self):
        s = self.service
        out = ["# HELP http_requests_total Requests handled.", "# TYPE http_requests_total counter"]
        with self.lock:
            for (m, p, st), n in sorted(self.counts.items()):
                out.append(f'http_requests_total{{service="{s}",method="{m}",path="{p}",status="{st}"}} {n}')
            out += ["# HELP http_request_duration_seconds Request latency.", "# TYPE http_request_duration_seconds histogram"]
            for (m, p), h in sorted(self.hist.items()):
                lab = f'service="{s}",method="{m}",path="{p}"'
                for i, b in enumerate(self.buckets):
                    out.append(f'http_request_duration_seconds_bucket{{{lab},le="{b}"}} {h[i]}')
                out.append(f'http_request_duration_seconds_bucket{{{lab},le="+Inf"}} {h[len(self.buckets)]}')
                out.append(f"http_request_duration_seconds_sum{{{lab}}} {h[-1]}")
                out.append(f"http_request_duration_seconds_count{{{lab}}} {h[len(self.buckets)]}")
        return "\n".join(out) + "\n"


METRICS = Metrics(SERVICE)
_payment_ids = iter(range(1, 10**9))
_id_lock = threading.Lock()


def log(**fields):
    sys.stdout.write(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "service": SERVICE, "team": TEAM, **fields}) + "\n")
    sys.stdout.flush()


def route(path):
    """Return (status, content_type, body) for a GET path."""
    if path == "/healthz":
        return 200, "text/plain", b"ok\n"
    if path == "/metrics":
        return 200, "text/plain; version=0.0.4", METRICS.render().encode()
    if path == "/pay":
        with _id_lock:
            pid = next(_payment_ids)
        return 200, "application/json", json.dumps({"status": "approved", "payment_id": pid}).encode()
    return 404, "application/json", b'{"error":"not found"}'


class Handler(BaseHTTPRequestHandler):
    server_version = "demo"

    def do_GET(self):  # noqa: N802 (stdlib name)
        start = time.perf_counter()
        path = self.path.split("?", 1)[0]
        status, ctype, body = route(path)
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        dur = time.perf_counter() - start
        METRICS.observe("GET", path, status, dur)
        if path != "/metrics":  # scrapes would drown the application logs
            log(level="info", msg="request", method="GET", path=path, status=status, duration_ms=round(dur * 1000, 2))

    def log_message(self, *args):  # silence the default stderr access log; we emit JSON
        pass


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8080"))
    log(level="info", msg="starting", port=port)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
