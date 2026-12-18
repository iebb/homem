#!/usr/bin/env python3
"""One local failure/retry pair for testFeedbackRetryWithFourImages; start fresh per run."""

import base64
import hashlib
import json
import struct
from http.server import BaseHTTPRequestHandler, HTTPServer


MESSAGE = "Could I preview each image at full size before sending my message?"
SIZES = [(600, 800), (900, 600), (720, 720), (960, 540)]
METADATA = {"appVersion", "appBuild", "deviceModel", "osVersion", "locale"}


def jpeg_size(data):
    """Inspect JPEG segments, not just the filename, media type or SOI prefix."""
    if not data.startswith(b"\xff\xd8") or not data.endswith(b"\xff\xd9"):
        raise ValueError("invalid JPEG boundaries")
    offset = 2
    size = None
    while offset + 4 < len(data):
        prefix, marker, length = struct.unpack_from(">BBH", data, offset)
        end = offset + 2 + length
        if prefix != 0xFF or length < 2 or end > len(data) - 2:
            raise ValueError("invalid JPEG segment")
        if marker in (0xC0, 0xC1, 0xC2) and length >= 8:
            height, width = struct.unpack_from(">HH", data, offset + 5)
            size = (width, height)
        if marker == 0xDA:  # Start of scan; require a frame and actual scan payload.
            if size is not None and length >= 6 and end + 256 < len(data) - 2:
                return size
            break
        offset = end
    raise ValueError("missing JPEG frame or scan")


def validated_digest(body):
    report = json.loads(body)
    if not isinstance(report, dict) or report.keys() != METADATA | {"message", "images"}:
        raise ValueError("unexpected report fields")
    if report["message"] != MESSAGE or not all(isinstance(report[k], str) for k in METADATA):
        raise ValueError("unexpected message or metadata")
    images = report["images"]
    if not isinstance(images, list) or len(images) != len(SIZES):
        raise ValueError("expected four images")
    unique = set()
    for image, size in zip(images, SIZES):
        if not isinstance(image, dict) or image.keys() != {"mediaType", "data"}:
            raise ValueError("unexpected attachment fields")
        if image["mediaType"] != "image/jpeg" or not isinstance(image["data"], str):
            raise ValueError("expected base64 JPEG")
        data = base64.b64decode(image["data"], validate=True)
        if jpeg_size(data) != size:
            raise ValueError("unexpected illustration dimensions or order")
        unique.add(hashlib.sha256(data).digest())
    if len(unique) != 4:
        raise ValueError("duplicate image")
    # JSONSerialization may reorder keys between calls. Preserve array order and every value.
    canonical = json.dumps(report, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(canonical).hexdigest()


class Receiver(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/v1/ingest/feedback":
            return self.send_error(404)
        if self.headers.get("Authorization") != "Bearer local-sample-only" or "Cookie" in self.headers:
            return self.send_error(403)
        if self.headers.get_content_type() != "application/json":
            return self.send_error(415)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 2 * 1024 * 1024:
                return self.send_error(413)
            digest = validated_digest(self.rfile.read(length))
        except (ValueError, RecursionError):
            return self.send_error(422, "Invalid feedback fixture")

        if self.server.first_digest is None:
            self.server.first_digest = digest
            status = 503
        elif self.server.first_digest == digest and not self.server.accepted:
            self.server.accepted = True
            status = 201
        else:
            return self.send_error(409, "Changed or repeated retry")
        print(f"Validated synthetic text and 4 distinct JPEGs; sha256={digest} HTTP {status}", flush=True)
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 18769), Receiver) as server:
        server.first_digest = None
        server.accepted = False
        print("Local feedback receiver ready on 127.0.0.1:18769", flush=True)
        server.serve_forever()
