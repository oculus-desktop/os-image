#!/usr/bin/python3
"""Adds Orbylis Desktop's signing keys for its OS image to containers' signature policy."""
import json
import sys

path = sys.argv[1]
with open(path) as file:
    policy = json.load(file)
policy["transports"]["docker"]["ghcr.io/orbylis/os-image"] = [{
    "type": "sigstoreSigned",
    "keyPaths": ["/usr/share/orbylis/keys/orbylis-os.pub", "/usr/share/orbylis/keys/orbylis-os-backup.pub"],
    "signedIdentity": {"type": "matchRepository"},
}]
with open(path, "w") as file:
    json.dump(policy, file, indent=4)
    file.write("\n")
