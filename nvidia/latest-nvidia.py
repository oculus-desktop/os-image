#!/usr/bin/env python3
"""Print the newest NVIDIA driver version available for a Fedora release, as "<version> <repo-url>".

NVIDIA publishes one repo per Fedora release and lags new releases, so fall back to the newest earlier
release that carries nvidia-open (same rule as nvidia/lib.sh nvidia_repo_url). Usage: latest-nvidia.py 45
"""
import gzip
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET

BASE = "https://developer.download.nvidia.com/compute/cuda/repos"
NS = {"c": "http://linux.duke.edu/metadata/common", "r": "http://linux.duke.edu/metadata/repo"}


def fetch(url):
    with urllib.request.urlopen(url, timeout=60) as r:
        return r.read()


def versions(repo):
    try:
        md = ET.fromstring(fetch(f"{repo}/repodata/repomd.xml"))
    except Exception:
        return []
    href = None
    for d in md.findall("r:data", NS):
        if d.get("type") == "primary":
            href = d.find("r:location", NS).get("href")
    if not href:
        return []
    root = ET.fromstring(gzip.decompress(fetch(f"{repo}/{href}")))
    out = set()
    for p in root.findall("c:package", NS):
        if p.find("c:name", NS).text == "nvidia-open":
            out.add(p.find("c:version", NS).get("ver"))
    return list(out)


def key(v):
    return [int(x) for x in re.findall(r"\d+", v)]


def main():
    start = int(sys.argv[1])
    for n in range(start, start - 4, -1):
        repo = f"{BASE}/fedora{n}/x86_64"
        vs = versions(repo)
        if vs:
            print(max(vs, key=key), repo)
            return
    sys.exit(f"no NVIDIA driver repo found for Fedora {start} or the 3 previous releases")


main()
