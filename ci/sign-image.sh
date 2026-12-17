#!/bin/bash
# CI: sign a pushed image, keyless (the workflow's GitHub identity, for people who verify by hand) and with our key
# (what installed systems verify, /etc/containers/policy.json), then check the key signature against the public key the
# image ships.
# Usage: sign-image.sh <image@digest> [registry-token]
# Env:   COSIGN_PRIVATE_KEY, COSIGN_PASSWORD (the primary key pair)
#        OCULUS_ROOT (tests: the os-image checkout)
set -euo pipefail
image="${1:?image@digest}"
root="${OCULUS_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
pub="$root/rootfs/usr/share/oculus/keys/oculus-os.pub"
policy="$root/rootfs/etc/containers/policy.json"
case "$image" in *@sha256:*) ;; *) echo "sign: $image is not pinned by digest" >&2; exit 1 ;; esac

# Once images enforce signatures, publishing without the key would strand every installed system. Before that
# (no policy in the image yet), keyless alone is still a valid release.
if [ -z "${COSIGN_PRIVATE_KEY:-}" ] || [ ! -r "$pub" ]; then
    if [ -e "$policy" ]; then
        echo "sign: the image enforces signatures but the signing key or $pub is missing" >&2
        exit 1
    fi
    echo "::warning::no signing key configured: signing keyless only"
    key=""
else
    key=1
fi

# cosign does not read podman's auth, so log in with its own credential store
if [ -n "${2:-}" ]; then
    echo "$2" | cosign login ghcr.io -u "${GITHUB_ACTOR:-ci}" --password-stdin
fi
cosign sign --yes "$image"
[ -n "$key" ] || exit 0
cosign sign --yes --key env://COSIGN_PRIVATE_KEY "$image"
cosign verify --key "$pub" "$image" >/dev/null
echo "sign: $image is signed and verifies against $(basename "$pub")"
