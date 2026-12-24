import http.client
import json
import threading
import time
import unittest
from unittest.mock import patch

from getalmix.ui.server import create_server


class UITests(unittest.TestCase):
    def setUp(self):
        self.server = create_server("127.0.0.1", 0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.port = self.server.server_address[1]

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def request(self, method, path, body=None, headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        request_headers = {"Content-Type": "application/json"} if body is not None else {}
        if headers:
            request_headers.update(headers)
        connection.request(method, path, body=body, headers=request_headers)
        response = connection.getresponse()
        data = response.read()
        response_headers = dict(response.getheaders())
        connection.close()
        return response.status, data, response_headers

    def test_health_and_index_are_local(self):
        status, data, _ = self.request("GET", "/api/health")
        self.assertEqual(status, 200)
        self.assertTrue(json.loads(data)["local"])
        status, data, headers = self.request("GET", "/")
        self.assertEqual(status, 200)
        self.assertIn(b"getalmix", data)
        self.assertIn(b'/app.js', data)
        self.assertNotIn(b"<script>", data)
        self.assertIn("script-src 'self'", headers["Content-Security-Policy"])
        self.assertNotIn("script-src 'self' 'unsafe-inline'", headers["Content-Security-Policy"])
        status, data, _ = self.request("GET", "/app.js")
        self.assertEqual(status, 200)
        self.assertIn(b"fetch", data)

    def test_invalid_job_request_is_rejected(self):
        status, data, _ = self.request("POST", "/api/assemble", b"{}")
        self.assertEqual(status, 400)
        self.assertIn("url", json.loads(data)["error"])

    def test_cross_origin_post_is_rejected(self):
        body = json.dumps({"url": "https://example.org/media.m3u8"}).encode()
        status, data, _ = self.request(
            "POST",
            "/api/assemble",
            body,
            headers={"Origin": "http://evil.example"},
        )
        self.assertEqual(status, 403)
        self.assertIn("not allowed", json.loads(data)["error"])

    def test_foreign_host_is_rejected(self):
        status, _, _ = self.request(
            "GET", "/api/health", headers={"Host": "evil.example"}
        )
        self.assertEqual(status, 403)

    def test_same_origin_and_localhost_alias_are_allowed(self):
        status, _, _ = self.request(
            "GET",
            "/api/health",
            headers={
                "Host": f"localhost:{self.port}",
                "Origin": f"http://localhost:{self.port}",
            },
        )
        self.assertEqual(status, 200)

    def test_non_json_and_invalid_timeout_are_rejected(self):
        status, _, _ = self.request(
            "POST",
            "/api/assemble",
            b"{}",
            headers={"Content-Type": "text/plain"},
        )
        self.assertEqual(status, 415)
        body = json.dumps({"url": "https://example.org/a.m3u8", "timeout": float("nan")}).encode()
        status, _, _ = self.request("POST", "/api/assemble", body)
        self.assertEqual(status, 400)

    def test_valid_job_is_accepted_and_completes(self):
        body = json.dumps({"url": "https://example.org/media.m3u8"}).encode()
        with patch(
            "getalmix.ui.server.assemble",
            return_value={"output": "/tmp/getalmix-test.ts", "sha256": "abc123"},
        ):
            status, data, _ = self.request("POST", "/api/assemble", body)
            self.assertEqual(status, 202)
            job_id = json.loads(data)["id"]
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                status, data, _ = self.request("GET", "/api/jobs/" + job_id)
                self.assertEqual(status, 200)
                job = json.loads(data)
                if job["status"] == "done":
                    break
                time.sleep(0.01)
            else:
                self.fail("The local job did not complete")
            self.assertEqual(job["result"]["output"], "/tmp/getalmix-test.ts")

    def test_public_bind_address_is_refused(self):
        with self.assertRaises(ValueError):
            create_server("0.0.0.0", 0)


if __name__ == "__main__":
    unittest.main()
