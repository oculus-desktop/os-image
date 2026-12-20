#!/usr/bin/python3
"""A read only registry on localhost:5000 for upgrade-check.sh: images of one empty layer that differ in their labels.

usage: fake-registry.py <dir>   where <dir>/<tag>.json holds the labels of the image tagged <tag>
"""
import gzip
import hashlib
import http.server
import io
import json
import pathlib
import sys
import tarfile

OCI = "application/vnd.oci.image."
directory = pathlib.Path(sys.argv[1])


def digest(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def image(tag):
    plain = io.BytesIO()
    tarfile.open(fileobj=plain, mode="w").close()
    layer = gzip.compress(plain.getvalue(), mtime=0)
    labels = {"containers.bootc": "1", **json.loads((directory / f"{tag}.json").read_text())}
    config = json.dumps({"architecture": "amd64", "os": "linux", "config": {"Labels": labels},
                         "rootfs": {"type": "layers", "diff_ids": [digest(plain.getvalue())]}}).encode()
    manifest = json.dumps({"schemaVersion": 2, "mediaType": OCI + "manifest.v1+json",
                           "config": {"mediaType": OCI + "config.v1+json", "digest": digest(config), "size": len(config)},
                           "layers": [{"mediaType": OCI + "layer.v1.tar+gzip", "digest": digest(layer),
                                       "size": len(layer)}]}).encode()
    return manifest, {digest(config): config, digest(layer): layer}


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, data, kind, body):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Docker-Content-Digest", digest(data))
        self.end_headers()
        if body:
            self.wfile.write(data)

    def do_GET(self, body=True):
        parts = self.path.strip("/").split("/")
        if parts == ["v2"]:
            return self.reply(b"{}", "application/json", body)
        images = {path.stem: image(path.stem) for path in directory.glob("*.json")}
        if len(parts) == 4 and parts[2] == "manifests":
            for tag, (manifest, _) in images.items():
                if parts[3] in (tag, digest(manifest)):
                    return self.reply(manifest, OCI + "manifest.v1+json", body)
        if len(parts) == 4 and parts[2] == "blobs":
            for _, blobs in images.values():
                if parts[3] in blobs:
                    return self.reply(blobs[parts[3]], "application/octet-stream", body)
        self.send_error(404)

    def do_HEAD(self):
        self.do_GET(body=False)


http.server.ThreadingHTTPServer(("127.0.0.1", 5000), Handler).serve_forever()
