#!/usr/bin/env python3
"""In-memory registry for push.sh that rejects the first N manifest uploads, the way ghcr.io does when it does not
see a layer it has just accepted. Prints its port on stdout. GET /stats returns what was uploaded."""
import collections
import hashlib
import http.server
import json
import re
import sys
import uuid

failures = int(sys.argv[1])
blobs, manifests, uploads = {}, {}, {}
blob_uploads = collections.Counter()
rejected = 0


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body=b"", **headers):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        if "Content_Length" not in headers:
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def body(self):
        if self.headers.get("Transfer-Encoding", "").lower() != "chunked":
            return self.rfile.read(int(self.headers.get("Content-Length") or 0))
        data = b""
        while size := int(self.rfile.readline().split(b";")[0], 16):
            data += self.rfile.read(size)
            self.rfile.readline()
        self.rfile.readline()
        return data

    def do_GET(self):
        if self.path == "/v2/":
            return self.reply(200)
        if self.path == "/stats":
            return self.reply(200, json.dumps({
                "rejected": rejected,
                "blob_uploads": blob_uploads,
                "tags": {ref: digest for ref, (digest, _, _) in manifests.items() if not ref.startswith("sha256:")},
            }).encode())
        kind, ref = re.match(r"/v2/.+/(blobs|manifests)/([^?]+)", self.path).groups()
        if kind == "blobs" and ref in blobs:
            return self.reply(200, blobs[ref], Docker_Content_Digest=ref)
        if kind == "manifests" and ref in manifests:
            digest, media_type, data = manifests[ref]
            return self.reply(200, data, Docker_Content_Digest=digest, Content_Type=media_type)
        self.reply(404)

    do_HEAD = do_GET

    def do_POST(self):
        self.body()
        upload = str(uuid.uuid4())
        uploads[upload] = b""
        self.reply(202, Location=f"{self.path.split('?')[0].rstrip('/')}/{upload}")

    def do_PATCH(self):
        uploads[self.path.split("?")[0].rsplit("/", 1)[1]] += self.body()
        self.reply(202, Location=self.path)

    def do_PUT(self):
        global rejected
        data = self.body()
        if "/blobs/uploads/" in self.path:
            data = uploads.pop(self.path.split("?")[0].rsplit("/", 1)[1]) + data
            digest = "sha256:" + hashlib.sha256(data).hexdigest()
            blobs[digest] = data
            blob_uploads[digest] += 1
            return self.reply(201, Docker_Content_Digest=digest)
        if rejected < failures:
            rejected += 1
            error = {"code": "MANIFEST_BLOB_UNKNOWN", "message": "blob unknown to registry"}
            return self.reply(404, json.dumps({"errors": [error]}).encode(), Content_Type="application/json")
        digest = "sha256:" + hashlib.sha256(data).hexdigest()
        entry = (digest, self.headers["Content-Type"], data)
        manifests[self.path.rsplit("/", 1)[1]] = manifests[digest] = entry
        self.reply(201, Docker_Content_Digest=digest)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
