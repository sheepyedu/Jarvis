"""Exercise the local UI contract without a browser or any user files."""

import json
import unittest
from http.client import HTTPConnection
from threading import Thread

from privacy_local.__main__ import LocalServer
from privacy_local.engine import Engine


class LoopbackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        engine = cls.enterClassContext(Engine())
        cls.server = cls.enterClassContext(LocalServer(engine))
        worker = Thread(target=cls.server.serve_forever, args=(0.02,), daemon=True)
        worker.start()
        cls.addClassCleanup(worker.join)
        cls.addClassCleanup(cls.server.shutdown)

    def post(self, data, overrides=None):
        headers = {
            "Content-Type": "application/json",
            "X-Local-Session": self.server.secret,
            "Origin": "http://" + self.server.host,
            **(overrides or {}),
        }
        conn = HTTPConnection(*self.server.server_address, timeout=5)
        try:
            conn.request("POST", "/api", json.dumps(data).encode(), headers)
            response = conn.getresponse()
            self.assertIn("no-store", response.getheader("Cache-Control"))
            return response.status, response.read()
        finally:
            conn.close()

    def test_reject_wrong_session_origin_host_and_content_type(self):
        for header, value in [
            ("X-Local-Session", "invalid"),
            ("Origin", "https://example.org"),
            ("Host", "example.org"),
            ("Content-Type", "text/plain"),
        ]:
            with self.subTest(header=header):
                status, _ = self.post({"action": "info"}, {header: value})
                self.assertEqual(status, 403)

    def test_no_input_in_responses(self):
        text = "april.k+paper@example.org"
        status, body = self.post({"action": "detect", "text": text})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["current"]["decision"], "private")
        self.assertNotIn(text.encode(), body)
        status, body = self.post({"action": "learn", "text": text, "revision": 0})
        self.assertEqual(status, 400)
        self.assertNotIn(text.encode(), body)

    def test_memory_is_opt_in(self):
        status, body = self.post({"action": "info"})
        self.assertEqual(status, 200)
        self.assertNotIn("reviewMemory", json.loads(body))
        status, _ = self.post({"action": "review-open"})
        self.assertEqual(status, 400)

    def test_reject_oversized_request(self):
        # The server can respond before a large upload finishes.
        status, _ = self.post({}, {"Content-Length": "800001"})
        self.assertEqual(status, 413)
