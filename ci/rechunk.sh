#!/bin/bash
# Rechunk a freshly built image so each layer holds whole packages, the way Fedora's own base layers do, and publish it.
# `dnf` RUN layers rewrite the shared rpmdb, so build order alone cannot keep a layer's bytes stable; regrouping the
# finished image by package does. With --previous-build the grouping follows the last published image, so an unchanged
# package lands in a byte-identical layer and an update only re-ships the packages that changed.
#
#   AUTHFILE=<registry auth.json> ci/rechunk.sh <image> <previous-ref> <digestfile> <dest-ref>...
#
# <image> is in the user's podman storage; <previous-ref> is a registry reference (may not exist yet). The result is
# copied straight from the tool's OCI output to every <dest-ref> with skopeo, and its digest is written to <digestfile>.
# It must NOT be round-tripped through podman storage: that drops the per-layer `ostree.components` annotations, and
# then --previous-build cannot see that the published image is chunked ("not chunked, will create new image").
set -euo pipefail
AUTHFILE="${AUTHFILE:?registry auth file required}"
img="$1" prev="$2" digestfile="$3"; shift 3
[ "$#" -gt 0 ] || { echo "no destination given" >&2; exit 2; }
work="$(mktemp -d)"
trap 'sudo rm -rf "$work"; sudo podman rmi -f "$img" >/dev/null 2>&1 || true' EXIT

# rpm-ostree reads the image from containers-storage, which needs root: hand it a copy
podman save --format oci-archive -o "$work/in.tar" "$img"
sudo podman load -q -i "$work/in.tar" >/dev/null
rm -f "$work/in.tar"

sudo mkdir -p "$work/out"
echo '{"imageLayoutVersion":"1.0.0"}' | sudo tee "$work/out/oci-layout" >/dev/null
echo '{"schemaVersion":2,"manifests":[]}' | sudo tee "$work/out/index.json" >/dev/null
run() {
  sudo podman run --rm --privileged --security-opt label=disable \
    -v /var/lib/containers:/var/lib/containers -v "$work/out:/out" \
    -v "$AUTHFILE:/auth.json:ro" -e REGISTRY_AUTH_FILE=/auth.json "$img" \
    bash -c '
      # Package list for Settings: gzip+base64 "name evr" lines (~30 KB) in an image label, so the updater can show
      # what changes from the registry config blob alone, without downloading any layer.
      packages="$(rpm -qa --qf "%{NAME} %{EVR}\n" | sort | gzip -9n | base64 -w0)"
      exec rpm-ostree compose build-chunked-oci --bootc --format-version=2 --max-layers 128 \
        --label "org.oculus.packages=$packages" --from "$0" --output oci:/out "$@"
    ' "$img" "$@"
}
if [ -n "$prev" ] && sudo skopeo inspect --authfile "$AUTHFILE" --no-tags --raw "docker://$prev" >/dev/null 2>&1; then
  run --previous-build "docker://$prev"
else
  echo "no previous image to follow; planning layers fresh"; run
fi

first=1
for dest in "$@"; do
  for i in 1 2 3; do
    if sudo skopeo copy -q --authfile "$AUTHFILE" ${first:+--digestfile "$work/digest"} "oci:$work/out" "docker://$dest"; then break; fi
    [ "$i" = 3 ] && { echo "pushing $dest failed" >&2; exit 1; }
    echo "push failed (attempt $i)" >&2; sleep 15
  done
  first=""
done
sudo cat "$work/digest" > "$digestfile"
echo "rechunked and pushed: $(cat "$digestfile")"
