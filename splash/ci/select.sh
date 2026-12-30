#!/bin/bash
# What the upgrade image is built from: the published Oculus Desktop image, and the driver packages for its kernel.
# Writes key=value lines to $GITHUB_OUTPUT (or stdout): oculus_image, kernel_version, nvidia_version, nvidia_akmods.
# The NVIDIA driver is frozen at nvidia/frozen-driver: Universal Blue's packages for that kernel are used while they
# still have that driver, else the copy CI keeps (nvidia/ci-select.sh).
#
# Env: OCULUS_IMAGE (default the published one), FEDORA_VERSION (default 45), MIRROR
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
frozen=$(cat "$here/../../nvidia/frozen-driver")
ref=${OCULUS_IMAGE:-ghcr.io/oculus-desktop/os-image:latest}
fedora=${FEDORA_VERSION:-45}
mirror=${MIRROR:-ghcr.io/oculus-desktop}
out=${GITHUB_OUTPUT:-/dev/stdout}

fail() { echo "select: $*" >&2; exit 1; }
label() { jq -r --arg name "$1" '.Labels[$name] // empty' <<<"$info"; }

info=$(skopeo inspect --no-tags "docker://$ref") || fail "cannot read $ref"
repository=${ref%@*}
repository=${repository%:*}
# Once an upgrade image is published, `latest` is that: build again from the Oculus image it was built from
base=$(label org.oculus.upgrade.base)
if [ -n "$base" ]; then
    ref=$repository@$base
    info=$(skopeo inspect --no-tags "docker://$ref") || fail "cannot read $ref"
    [ -z "$(label org.oculus.upgrade.base)" ] || fail "$ref is an upgrade image too"
fi
digest=$(jq -r .Digest <<<"$info")
kernel=$(label org.oculus.kernel.version)
nvidia=$(label org.oculus.nvidia.version)
[ -n "$digest" ] && [ -n "$kernel" ] || fail "$ref does not say what kernel it has"
[ "$nvidia" = "$frozen" ] || fail "$ref has NVIDIA ${nvidia:-none}, not the frozen $frozen"

# Sets akmods to the pinned reference of $1:$2 if it is the frozen driver for that kernel
akmods=
try_akmods() {
    local found kernel_there nvidia_there
    found=$(skopeo inspect "docker://$1:$2" 2>/dev/null) || return 1
    kernel_there=$(jq -r '.Labels["ostree.linux"] // empty' <<<"$found")
    nvidia_there=$(jq -r '.Labels["io.github.ublue-os.akmods.fingerprint-inputs"] // empty | fromjson | .nvidia_akmod_evr' \
        <<<"$found" | sed -E 's/^[0-9]+://; s/-[^-]*$//')
    [ "$kernel_there" = "$kernel" ] && [ "$nvidia_there" = "$frozen" ] || return 1
    akmods=$1@$(jq -r .Digest <<<"$found")
}
try_akmods ghcr.io/ublue-os/akmods-nvidia-open "main-$fedora-$kernel" \
    || try_akmods "$mirror/akmods-nvidia-open" "frozen-$frozen" \
    || fail "no NVIDIA $frozen packages for kernel $kernel"

{
    echo "oculus_image=$repository@$digest"
    echo "kernel_version=$kernel"
    echo "nvidia_version=$nvidia"
    echo "nvidia_akmods=$akmods"
} >> "$out"
