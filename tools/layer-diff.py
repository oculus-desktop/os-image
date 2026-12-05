#!/usr/bin/env python3
"""Compare the layers of two published images: how much of the new image must a user download?

Usage: layer-diff.py <repo> <old-ref> <new-ref>      e.g. ghcr.io/oculus-desktop/os-image latest 20261205
Refs are tags or sha256 digests. Public repositories only (anonymous pull token). Prints a summary, and appends a
markdown table to $GITHUB_STEP_SUMMARY when set. Run it with `python3 -I`.
"""
import json, os, sys, urllib.request

ACCEPT = "application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json"


def get(url, token=None, accept=ACCEPT):
    req = urllib.request.Request(url, headers={"Accept": accept})
    if token:
        req.add_header("Authorization", "Bearer " + token)
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def main():
    repo, old, new = sys.argv[1:4]
    host, _, path = repo.partition("/")
    token = get(f"https://{host}/token?scope=repository:{path}:pull")["token"]

    def manifest(ref):
        return get(f"https://{host}/v2/{path}/manifests/{ref}", token)

    def history(m):
        cfg = get(f"https://{host}/v2/{path}/blobs/{m['config']['digest']}", token, "application/json")
        return [h.get("created_by", "") for h in cfg.get("history", []) if not h.get("empty_layer")]

    mo, mn = manifest(old), manifest(new)
    have = {l["digest"] for l in mo["layers"]}
    hist = history(mn)
    total = sum(l["size"] for l in mn["layers"])
    changed = [(i, l) for i, l in enumerate(mn["layers"]) if l["digest"] not in have]
    csize = sum(l["size"] for _, l in changed)
    line = (f"{len(changed)} of {len(mn['layers'])} layers differ from {old}: "
            f"{csize / 1e9:.2f} GB of {total / 1e9:.2f} GB ({100 * csize / total:.0f}%) to download")
    print(line)
    rows = sorted(changed, key=lambda x: -x[1]["size"])[:12]
    for i, l in rows:
        what = (hist[i] if i < len(hist) else "").replace("\n", " ")[:90]
        print(f"  #{i:<3} {l['size'] / 1e6:7.1f} MB  {what}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as f:
            f.write(f"### Layer changes vs `{old}`\n\n{line}\n\n| # | MB | layer |\n|---|---|---|\n")
            for i, l in rows:
                what = (hist[i] if i < len(hist) else "").replace("\n", " ").replace("|", "/")[:100]
                f.write(f"| {i} | {l['size'] / 1e6:.1f} | `{what}` |\n")


if __name__ == "__main__":
    main()
