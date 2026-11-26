#!/usr/bin/env python3
"""Small dependency-free local gateway for Sphere360 image enhancement."""

import base64
import json
import os
import sys
import urllib.error
import urllib.request
import uuid
from email.parser import BytesParser
from email.policy import default
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def load_local_env():
    """Load backend/.env without overriding variables supplied by the shell."""
    env_file = Path(__file__).with_name(".env")
    if not env_file.is_file():
        return

    for line in env_file.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].strip()
        name, separator, value = line.partition("=")
        name = name.strip()
        if not separator or not name or name in os.environ:
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        os.environ[name] = value


load_local_env()

MODEL = "gpt-image-2.6-sunburst"
SIZE = "2048x1024"
MAX_BYTES = int(os.getenv("SPHERE_AI_MAX_BYTES", str(12 * 1024 * 1024)))
PROMPT = """Edit this existing 360-degree equirectangular panoramic photograph of a real indoor environment.

Your primary task is to harmonize the colors and lighting across the entire panorama.

Important requirements:

1. Make walls that are originally the same white color appear consistently white throughout the image.
2. Correct visible color and exposure differences caused by photographs captured with different camera exposure settings.
3. Harmonize the ceiling, walls, and floor while preserving natural lighting.
4. Minimize the visibility of photographic stitching seams and abrupt color transitions.
5. Preserve the original room layout, furniture, people, computers, doors, windows, equipment, and architectural structure as closely as possible.
6. Do not intentionally add, remove, reposition, or redesign any objects.
7. Maintain realistic photographic textures.
8. Preserve the 360-degree equirectangular projection and its 2:1 aspect ratio.
9. Ensure that the left and right edges remain visually continuous for seamless 360-degree viewing.
10. Prioritize natural color consistency and photorealism over dramatic aesthetic enhancements.

The final result should look like the original physical environment photographed with consistent exposure and white balance."""


class RequestError(Exception):
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


def jpeg_size(data):
    """Return JPEG dimensions without a third-party image dependency."""
    if len(data) < 4 or data[:2] != b"\xff\xd8":
        raise RequestError("image must be a JPEG")
    pos = 2
    while pos + 9 <= len(data):
        if data[pos] != 0xFF:
            pos += 1
            continue
        while pos < len(data) and data[pos] == 0xFF:
            pos += 1
        marker = data[pos] if pos < len(data) else 0
        pos += 1
        if marker in (0xD8, 0xD9):
            continue
        if pos + 2 > len(data):
            break
        length = int.from_bytes(data[pos:pos + 2], "big")
        if length < 2 or pos + length > len(data):
            break
        if marker in range(0xC0, 0xC4) or marker in range(0xC5, 0xC8) or marker in range(0xC9, 0xCC) or marker in range(0xCD, 0xD0):
            if length >= 7:
                height = int.from_bytes(data[pos + 3:pos + 5], "big")
                width = int.from_bytes(data[pos + 5:pos + 7], "big")
                return width, height
        pos += length
    raise RequestError("could not decode JPEG dimensions")


def multipart_body(fields, file_field, filename, content):
    boundary = "----Sphere360" + uuid.uuid4().hex
    chunks = []
    for name, value in fields.items():
        chunks += [f"--{boundary}\r\n".encode(), f'Content-Disposition: form-data; name="{name}"\r\n\r\n'.encode(), str(value).encode(), b"\r\n"]
    chunks += [f"--{boundary}\r\n".encode(), f'Content-Disposition: form-data; name="{file_field}"; filename="{filename}"\r\n'.encode(), b"Content-Type: image/jpeg\r\n\r\n", content, b"\r\n", f"--{boundary}--\r\n".encode()]
    return b"".join(chunks), f"multipart/form-data; boundary={boundary}"


def openai_edit(image):
    key = os.getenv("OPENAI_API_KEY")
    if not key:
        raise RequestError("OPENAI_API_KEY is not configured", 503)
    body, content_type = multipart_body({
        "model": MODEL,
        "prompt": PROMPT,
        "size": SIZE,
        "quality": "high",
        "output_format": "jpeg",
        "n": "1",
    }, "image", "panorama.jpg", image)
    request = urllib.request.Request(
        os.getenv("OPENAI_API_URL", "https://api.openai.com/v1/images/edits"),
        data=body,
        headers={"Authorization": f"Bearer {key}", "Content-Type": content_type, "Accept": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=180) as response:
            payload = json.loads(response.read())
            request_id = response.headers.get("x-request-id")
    except urllib.error.HTTPError as error:
        detail = error.read(4096).decode("utf-8", "replace")
        raise RequestError(f"OpenAI returned HTTP {error.code}: {detail}", 502)
    except (urllib.error.URLError, TimeoutError) as error:
        raise RequestError(f"OpenAI request failed: {error}", 504)
    try:
        output = base64.b64decode(payload["data"][0]["b64_json"], validate=True)
    except (KeyError, IndexError, ValueError, TypeError) as error:
        raise RequestError(f"OpenAI response did not contain b64_json: {error}", 502)
    return output, {"request_id": request_id, "usage": payload.get("usage")}


class Handler(BaseHTTPRequestHandler):
    server_version = "Sphere360AI/0.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("[sphere360-ai] " + (fmt % args) + "\n")

    def send_json(self, status, payload):
        body = json.dumps(payload, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path != "/v1/panorama-enhancements":
            self.send_json(404, {"error": "not_found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "-1"))
            if length < 0 or length > MAX_BYTES + 64 * 1024:
                raise RequestError("request exceeds configured size limit")
            content_type = self.headers.get("Content-Type", "")
            if not content_type.startswith("multipart/form-data"):
                raise RequestError("Content-Type must be multipart/form-data")
            body = self.rfile.read(length)
            envelope = (f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n").encode() + body
            message = BytesParser(policy=default).parsebytes(envelope)
            image = None
            for part in message.iter_parts():
                if part.get_param("name", header="content-disposition") == "image":
                    image = part.get_payload(decode=True)
                    break
            if not image or len(image) > MAX_BYTES:
                raise RequestError("image is missing or exceeds the size limit")
            if jpeg_size(image) != (2048, 1024):
                raise RequestError("image must be exactly 2048x1024 JPEG")
            if os.getenv("SPHERE_AI_MOCK", "0") == "1":
                output, details = image, {"request_id": "mock", "usage": None}
            else:
                output, details = openai_edit(image)
            if jpeg_size(output) != (2048, 1024):
                raise RequestError("OpenAI output failed 2048x1024 validation", 502)
            self.send_json(200, {"image_base64": base64.b64encode(output).decode("ascii"), "metadata": {"model": MODEL, **details}})
        except RequestError as error:
            self.send_json(error.status, {"error": str(error)})
        except Exception as error:
            self.send_json(500, {"error": f"internal_error: {error}"})


def main():
    host = os.getenv("SPHERE_AI_HOST", "0.0.0.0")
    port = int(os.getenv("SPHERE_AI_PORT", "8787"))
    if os.getenv("SPHERE_AI_MOCK", "0") != "1" and not os.getenv("OPENAI_API_KEY"):
        print("warning: OPENAI_API_KEY is not set; requests will return 503", file=sys.stderr)
    print(f"Sphere360 AI backend listening on http://{host}:{port}")
    ThreadingHTTPServer((host, port), Handler).serve_forever()


if __name__ == "__main__":
    main()
