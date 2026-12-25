#!/bin/bash
# CI: decide what to build. The NVIDIA driver and the kernel come from Universal Blue's prebuilt akmods image
# (ghcr.io/ublue-os/akmods-nvidia-open, signed with their key, which Easy Anti-Cheat accepts): the image uses the
# kernel those modules were built for, which can trail Fedora's newest kernel by a few days. The kernel also needs
# Universal Blue's akmods image (the gaming hardware modules), so it is the newest one both images have. Writes key=value lines
# to $GITHUB_OUTPUT (or stdout):
#   nvidia_version, kernel_version, newest_kernel, held_back, changed (true|false), base_digest, nvidia_akmods,
#   ublue_akmods (the akmods images pinned by digest, passed to the build as NVIDIA_AKMODS and UBLUE_AKMODS)
# Usage: ci-select.sh <image-ref>
# Env:   FEDORA_VERSION (default 45), AKMODS_FLAVOR (ublue kernel flavor, default main = stock Fedora kernel)
set -euo pipefail
image="$1"
fedora="${FEDORA_VERSION:-45}"
flavor="${AKMODS_FLAVOR:-main}"
out="${GITHUB_OUTPUT:-/dev/stdout}"

akmods_repo="ghcr.io/ublue-os/akmods-nvidia-open"
# The gaming hardware modules; Universal Blue tags every build of both images with the kernel's name
drivers_repo="ghcr.io/ublue-os/akmods"

# Reads digest, kernel and nvidia (the driver version) from the NVIDIA akmods image tagged $1.
read_akmods() {
    local info
    info="$(skopeo inspect "docker://$akmods_repo:$1")"
    digest="$(jq -r .Digest <<<"$info")"
    kernel="$(jq -r '.Labels["ostree.linux"] // empty' <<<"$info")"
    # "3:620.85.02-2.fc45" -> 620.85.02
    nvidia="$(jq -r '.Labels["io.github.ublue-os.akmods.fingerprint-inputs"] // empty | fromjson | .nvidia_akmod_evr' <<<"$info" \
              | sed -E 's/^[0-9]+://; s/-[^-]*$//')"
    [ -n "$digest" ] && [ -n "$kernel" ] && [ -n "$nvidia" ] \
        || { echo "cannot read kernel/driver from $akmods_repo:$1 (digest=$digest kernel=$kernel nvidia=$nvidia)" >&2; exit 1; }
}
drivers_digest_for() { skopeo inspect --no-tags --format '{{.Digest}}' "docker://$drivers_repo:$flavor-$fedora-$1"; }

read_akmods "$flavor-$fedora"
if ! drivers_digest="$(drivers_digest_for "$kernel")"; then
    # Universal Blue builds the two images separately, and one can fail: go back to the hardware modules' newest kernel
    older="$(skopeo inspect --no-tags "docker://$drivers_repo:$flavor-$fedora" | jq -r '.Labels["ostree.linux"] // empty')"
    [ -n "$older" ] && [ "$older" != "$kernel" ] \
        || { echo "no $drivers_repo build for kernel $kernel" >&2; exit 1; }
    echo "no $drivers_repo build for kernel $kernel yet, holding back to $older" >&2
    read_akmods "$flavor-$fedora-$older"
    [ "$kernel" = "$older" ] || { echo "$akmods_repo:$flavor-$fedora-$older is built for $kernel" >&2; exit 1; }
    drivers_digest="$(drivers_digest_for "$kernel")" || { echo "no $drivers_repo build for kernel $kernel" >&2; exit 1; }
fi
echo "Universal Blue akmods: NVIDIA $nvidia for kernel $kernel ($digest)" >&2

base="quay.io/fedora/fedora-bootc:$fedora"
podman pull -q "$base" >/dev/null
base_digest="$(podman image inspect --format '{{.Digest}}' "$base")"

# Newest kernel Fedora offers (or the base image's own), to report when the akmods lag behind it.
arch="$(uname -m)"
newest="$(podman run --rm "$base" bash -c \
    "dnf -q repoquery --showduplicates --qf '%{version}-%{release}.%{arch}\n' kernel-core 2>/dev/null; cd /usr/lib/modules && echo *" \
    | grep -E "\.$arch\$" | sort -uV | tail -n1)"
[ -n "$newest" ] || newest="$kernel"

published="$(skopeo inspect --no-tags "docker://$image:latest" 2>/dev/null || true)"
pub_kernel="$(jq -r '.Labels["org.oculus.kernel.version"] // empty' <<<"$published" 2>/dev/null || true)"
pub_nvidia="$(jq -r '.Labels["org.oculus.nvidia.version"] // empty' <<<"$published" 2>/dev/null || true)"

held=false; [ "$kernel" = "$newest" ] || held=true
# The nightly run always rebuilds (it also picks up Fedora updates that arrived since the last image); the outputs
# below say whether the driver or kernel actually changed.
changed=false
{ [ "$kernel" != "$pub_kernel" ] || [ "$nvidia" != "$pub_nvidia" ]; } && changed=true
{
    echo "nvidia_version=$nvidia"; echo "kernel_version=$kernel"; echo "newest_kernel=$newest"
    echo "held_back=$held"; echo "changed=$changed"; echo "base_digest=$base_digest"
    echo "nvidia_akmods=$akmods_repo@$digest"
    echo "ublue_akmods=$drivers_repo@$drivers_digest"
} >> "$out"
