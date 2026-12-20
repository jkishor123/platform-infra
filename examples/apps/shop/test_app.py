"""Unit tests for the shop demo service (stdlib only). Run: python3 -I examples/apps/shop/test_app.py"""
import importlib.util
import json
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location("app", Path(__file__).with_name("app.py"))
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)


class FakeCheckout(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        body = b'{"status": "approved", "payment_id": 7}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def serve(handler):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


class ShopTests(unittest.TestCase):
    def setUp(self):
        self.fake = serve(FakeCheckout)
        self.shop = serve(app.Handler)
        self._orig = app.CHECKOUT_URL
        app.CHECKOUT_URL = f"http://127.0.0.1:{self.fake.server_address[1]}"

    def tearDown(self):
        app.CHECKOUT_URL = self._orig
        self.fake.shutdown()
        self.shop.shutdown()

    def get(self, path):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{self.shop.server_address[1]}{path}", timeout=5) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def test_buy_calls_checkout(self):
        status, body = self.get("/buy")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"order": "placed", "payment": {"status": "approved", "payment_id": 7}})

    def test_buy_is_502_when_checkout_is_down(self):
        self.fake.shutdown()
        self.fake.server_close()
        app.CHECKOUT_URL = "http://127.0.0.1:9"
        status, body = self.get("/buy")
        self.assertEqual(status, 502)
        self.assertEqual(json.loads(body), {"order": "failed"})

    def test_healthz_and_metrics(self):
        self.assertEqual(self.get("/healthz"), (200, "ok\n"))
        self.get("/buy")
        self.assertIn('http_requests_total{service="storefront",method="GET",path="/buy",status="200"}', self.get("/metrics")[1])


if __name__ == "__main__":
    unittest.main()
