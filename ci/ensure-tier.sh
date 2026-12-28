#!/bin/bash
# CI: make sure tier 1 (the Fedora/NVIDIA part of the image, stage fedora-tier of the Containerfile) is published and
# current, rebuilding it only when what would go into it changed.
#
# Fingerprint (label org.oculus.tier1.intent on the published image):
#   the version of every package tier 1 would contain (the Containerfile's resolve stage, which installs nothing), the
#   kernel, and the scripts and certificates that put files in the image without a package.
#
# Outputs (GITHUB_OUTPUT): tier (image@digest to pass as FEDORA_TIER, empty = build tier 1 inside the final build),
#                          tier_rebuilt (true|false)
# Env: IMAGE, CHANNEL (latest|dev), CAN_PUSH (1|""), KERNEL_VERSION, NVIDIA_VERSION, NVIDIA_AKMODS, UBLUE_AKMODS (akmods images@digest),
#      AUTHFILE (registry auth file for rechunk), BASE_DIGEST, FORCE (1 = always rebuild)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/.."
. "$here/lib.sh"
repo="$IMAGE-base"; channel="${CHANNEL:-dev}"

if [ -z "${CAN_PUSH:-}" ]; then
    echo "tier 1: not publishing in this run (pull request), tier 1 is built inside the final build" >&2
    emit tier ""; emit tier_rebuilt false; exit 0
fi

build_args=(--build-arg "KERNEL_VERSION=$KERNEL_VERSION" --build-arg "NVIDIA_VERSION=$NVIDIA_VERSION"
            --build-arg "NVIDIA_AKMODS=${NVIDIA_AKMODS:?}" --build-arg "UBLUE_AKMODS=${UBLUE_AKMODS:?}")
# A tier rebuild below reuses this stage
podman build --pull=always --target resolve "${build_args[@]}" -t "$repo:resolve" "$root" >&2
versions="$(podman run --rm "$repo:resolve" cat /tier1/versions)"
[ -n "$versions" ] || { echo "the resolve stage listed nothing" >&2; exit 1; }

intent="$( { printf '%s\n' "$versions" "$KERNEL_VERSION"
             cat "$root/drivers/install.sh"
             cat "$root/nvidia/pin-kernel.sh" "$root/nvidia/sync-kernel-pkgs.sh" "$root/nvidia/install-userspace.sh" "$root/nvidia/lib.sh" \
                "$root/nvidia/akmods-ublue.der" "$root/nvidia/oculus-module-signing.der"; } | fp)"
echo "tier 1 intent fingerprint: $intent" >&2

rebuild=1; reason="no published tier 1"
if [ "${FORCE:-}" = 1 ]; then reason="forced"
elif podman pull -q "$repo:$channel" >/dev/null 2>&1; then
    pub="$(label "$repo:$channel" org.oculus.tier1.intent)"
    if [ "$pub" = "$intent" ]; then rebuild=0
    else reason="package versions or scripts changed ($pub -> $intent)"; fi
fi

if [ "$rebuild" = 0 ]; then
    echo "tier 1 unchanged, reusing $(repo_digest "$repo:$channel")" >&2
    emit tier "$(repo_digest "$repo:$channel")"; emit tier_rebuilt false; exit 0
fi

echo "rebuilding tier 1: $reason" >&2
args=(--pull=always --target fedora-tier "${build_args[@]}"
      --label "org.oculus.tier1.intent=$intent" --label "org.oculus.base.digest=$BASE_DIGEST")
podman build "${args[@]}" -t "$repo:ci" "$root" >&2
# Regroup by package and publish, following the published tier: a Fedora update then re-ships only the packages that
# changed, not whole dnf layers. Only done here, on the days tier 1 rebuilds; Oculus-only builds never pay for it. (Rechunking
# the final image too would lump the seed, initramfs and rootfs/ into one layer that any Oculus change rewrites.)
# ci/rechunk.sh pushes the tool's own OCI output: going through podman storage would drop the layer annotations.
ci/rechunk.sh "$repo:ci" "$repo:$channel" "$root/tier-digest" "$repo:$channel" "$repo:$(date -u +%Y%m%d)-$channel" >&2
emit tier "$repo@$(cat "$root/tier-digest")"; emit tier_rebuilt true
