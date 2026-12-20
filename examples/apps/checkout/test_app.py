"""Unit tests for the checkout demo service (stdlib only). Run: python3 -I examples/apps/checkout/test_app.py"""
import importlib.util
import json
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location("app", Path(__file__).with_name("app.py"))
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)


class MetricsTests(unittest.TestCase):
    def test_counter_and_histogram_render(self):
        m = app.Metrics("checkout", buckets=(0.1, 1.0))
        m.observe("GET", "/pay", 200, 0.05)
        m.observe("GET", "/pay", 200, 0.5)
        text = m.render()
        self.assertIn('http_requests_total{service="checkout",method="GET",path="/pay",status="200"} 2', text)
        self.assertIn('http_request_duration_seconds_bucket{service="checkout",method="GET",path="/pay",le="0.1"} 1', text)
        self.assertIn('http_request_duration_seconds_bucket{service="checkout",method="GET",path="/pay",le="1.0"} 2', text)
        self.assertIn('le="+Inf"} 2', text)
        self.assertIn('http_request_duration_seconds_count{service="checkout",method="GET",path="/pay"} 2', text)

    def test_unknown_paths_share_one_label(self):
        m = app.Metrics("checkout")
        for p in ("/a", "/b", "/c"):
            m.observe("GET", p, 404, 0.001)
        self.assertEqual(m.render().count('path="other",status="404"'), 1)


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def get(self, path):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{self.port}{path}", timeout=3) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def test_healthz(self):
        self.assertEqual(self.get("/healthz"), (200, "ok\n"))

    def test_pay_returns_incrementing_ids(self):
        a, b = (json.loads(self.get("/pay")[1])["payment_id"] for _ in range(2))
        self.assertEqual(b, a + 1)

    def test_unknown_is_404_and_counted(self):
        self.assertEqual(self.get("/nope")[0], 404)
        self.assertIn('path="other",status="404"', self.get("/metrics")[1])

    def test_metrics_reflect_requests(self):
        self.get("/pay")
        self.assertIn('http_requests_total{service="checkout",method="GET",path="/pay",status="200"}', self.get("/metrics")[1])


if __name__ == "__main__":
    unittest.main()
