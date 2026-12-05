#!/bin/bash
# Rechunk the freshly built image so each layer holds whole packages, the way Fedora's own base layers do.
# `dnf` RUN layers rewrite the shared rpmdb, so build order alone cannot keep a layer's bytes stable; regrouping the
# finished image by package does. With --previous-build the grouping follows the last published image, so an unchanged
# package lands in a byte-identical layer and an update only re-ships the packages that changed.
#
#   AUTHFILE=<registry auth.json> ci/rechunk.sh <image> <previous-image-ref>   (needs sudo podman and skopeo)
#
# Replaces <image> in the user's podman storage with the rechunked image. <previous-image-ref> is a registry
# reference (e.g. ghcr.io/oculus-desktop/os-image:latest); when it cannot be read the layer plan starts fresh.
set -euo pipefail
AUTHFILE="${AUTHFILE:?registry auth file required}"
img="$1" prev="${2:-}"
work="$(mktemp -d)"
trap 'sudo podman rmi -f "localhost/rechunked:ci" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

# rpm-ostree reads the image from containers-storage, which needs root: hand it a copy
podman save --format oci-archive -o "$work/in.tar" "$img"
sudo podman load -q -i "$work/in.tar" >/dev/null
rm -f "$work/in.tar"

run() {
  sudo podman run --rm --privileged --security-opt label=disable \
    -v /var/lib/containers:/var/lib/containers -v "$AUTHFILE:/auth.json:ro" -e REGISTRY_AUTH_FILE=/auth.json "$img" \
    rpm-ostree compose build-chunked-oci --bootc --format-version=2 --max-layers 128 \
      --from "$img" --output containers-storage:localhost/rechunked:ci "$@"
}
if [ -n "$prev" ] && skopeo inspect --authfile "$AUTHFILE" --no-tags --raw "docker://$prev" >/dev/null 2>&1; then
  run --previous-build "docker://$prev" || { echo "::warning::rechunk with the previous layer plan failed; planning fresh"; run; }
else
  echo "no previous image to follow; planning layers fresh"; run
fi

# back into the user's storage under the original name
sudo skopeo copy -q containers-storage:localhost/rechunked:ci "oci:$work/out"
sudo chown -R "$(id -u):$(id -g)" "$work/out"
podman rmi -f "$img" >/dev/null 2>&1 || true
# podman, not skopeo: the runner only lets podman create the user namespace rootless storage needs
id="$(podman pull -q "oci:$work/out")"
podman tag "$id" "$img"
sudo podman rmi -f "$img" >/dev/null 2>&1 || true
podman image inspect --format 'rechunked: {{len .RootFS.Layers}} layers' "$img"
