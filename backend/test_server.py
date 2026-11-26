import unittest
import json
import os
import threading
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer

from server import Handler, RequestError, jpeg_size, multipart_body


def fake_jpeg(width=2048, height=1024):
    # SOI + baseline SOF marker with the dimensions used by the POC.
    segment = bytes([0xFF, 0xC0, 0x00, 0x11, 0x08])
    segment += height.to_bytes(2, "big") + width.to_bytes(2, "big")
    segment += bytes([0x03, 0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00])
    return b"\xff\xd8" + segment + b"\xff\xd9"


class BackendValidationTest(unittest.TestCase):
    def test_jpeg_size_is_checked_without_image_dependency(self):
        self.assertEqual(jpeg_size(fake_jpeg()), (2048, 1024))
        self.assertEqual(jpeg_size(fake_jpeg(1024, 1024)), (1024, 1024))

    def test_multipart_request_contains_required_fields_and_image(self):
        body, content_type = multipart_body({"model": "test", "n": 1}, "image", "panorama.jpg", fake_jpeg())
        self.assertIn(b'name="model"', body)
        self.assertIn(b'name="image"; filename="panorama.jpg"', body)
        self.assertIn(b"panorama.jpg", body)
        self.assertTrue(content_type.startswith("multipart/form-data; boundary="))

    def test_mock_endpoint_returns_simulated_image_without_openai(self):
        os.environ["SPHERE_AI_MOCK"] = "1"
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            image = fake_jpeg()
            body, content_type = multipart_body({"model": "test"}, "image", "panorama.jpg", image)
            connection = HTTPConnection("127.0.0.1", server.server_port, timeout=2)
            connection.request("POST", "/v1/panorama-enhancements", body, {"Content-Type": content_type, "Content-Length": str(len(body))})
            response = connection.getresponse()
            payload = json.loads(response.read())
            self.assertEqual(response.status, 200)
            self.assertEqual(payload["metadata"]["request_id"], "mock")
            self.assertEqual(jpeg_size(__import__("base64").b64decode(payload["image_base64"])), (2048, 1024))
        finally:
            server.shutdown()
            server.server_close()
            os.environ.pop("SPHERE_AI_MOCK", None)


if __name__ == "__main__":
    unittest.main()
