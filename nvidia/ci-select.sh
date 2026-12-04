#!/bin/bash
# CI: decide what to build. Picks the NVIDIA driver and the newest kernel it builds against, holding the
# kernel back when the newest one does not work. Writes key=value lines to $GITHUB_OUTPUT (or stdout):
#   nvidia_version, kernel_version, newest_kernel, held_back, changed (true|false), base_digest
# Usage: ci-select.sh <image-ref> <build-context-dir>
# Env:   EVENT_NAME (github event), MODULE_KEY_FILE (optional signing key), FEDORA_VERSION (default 45)
set -euo pipefail
image="$1"; ctx="$2"
fedora="${FEDORA_VERSION:-45}"
out="${GITHUB_OUTPUT:-/dev/stdout}"
here="$(cd "$(dirname "$0")" && pwd)"

read -r nvidia repo < <(python3 -I "$here/latest-nvidia.py" "$fedora")
echo "NVIDIA driver $nvidia from $repo" >&2

base="quay.io/fedora/fedora-bootc:$fedora"
podman pull -q "$base" >/dev/null
base_digest="$(podman image inspect --format '{{.Digest}}' "$base")"

# Candidate kernels, newest first: everything the updates repo offers, then the kernel of the published image
# (Koji still has it), so a hold-back always has somewhere to go. The base image's own kernel is included.
arch="$(uname -m)"
candidates="$(podman run --rm "$base" bash -c \
    "dnf -q repoquery --showduplicates --qf '%{version}-%{release}.%{arch}\n' kernel-core 2>/dev/null; cd /usr/lib/modules && echo *" \
    | grep -E "\.$arch\$" | sort -uV | tac | head -n 6)"
published="$(skopeo inspect --no-tags "docker://$image:latest" 2>/dev/null || true)"
pub_kernel="$(jq -r '.Labels["org.oculus.kernel.version"] // empty' <<<"$published" 2>/dev/null || true)"
pub_nvidia="$(jq -r '.Labels["org.oculus.nvidia.version"] // empty' <<<"$published" 2>/dev/null || true)"
[ -z "$pub_kernel" ] || candidates="$(printf '%s\n%s\n' "$candidates" "$pub_kernel" | awk '!seen[$0]++')"
newest="$(head -n1 <<<"$candidates")"

secret_args=()
unsigned=1
if [ -n "${MODULE_KEY_FILE:-}" ] && [ -s "$MODULE_KEY_FILE" ]; then
    secret_args=(--secret "id=module-signing-key,src=$MODULE_KEY_FILE"); unsigned=""
fi

chosen=""
for k in $candidates; do
    echo "::group::NVIDIA $nvidia against kernel $k" >&2
    if podman build -q --target nvidia-build \
         --build-arg "FEDORA_VERSION=$fedora" --build-arg "KERNEL_VERSION=$k" \
         --build-arg "NVIDIA_VERSION=$nvidia" --build-arg "ALLOW_UNSIGNED=$unsigned" \
         "${secret_args[@]}" -t "localhost/nvidia-gate:$k" "$ctx" >&2; then
        chosen="$k"; echo "::endgroup::" >&2; break
    fi
    echo "kernel $k does not build with NVIDIA $nvidia" >&2
    echo "::endgroup::" >&2
done
[ -n "$chosen" ] || { echo "no candidate kernel builds with NVIDIA $nvidia: refusing to publish" >&2; exit 1; }

held=false; [ "$chosen" = "$newest" ] || held=true
# The nightly run always rebuilds (as before: it also picks up Fedora and NVIDIA updates that arrived since the
# last image); the outputs below say whether the driver or kernel actually changed.
changed=false
{ [ "$chosen" != "$pub_kernel" ] || [ "$nvidia" != "$pub_nvidia" ]; } && changed=true
{
    echo "nvidia_version=$nvidia"; echo "kernel_version=$chosen"; echo "newest_kernel=$newest"
    echo "held_back=$held"; echo "changed=$changed"; echo "base_digest=$base_digest"
} >> "$out"
