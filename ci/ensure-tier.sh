#!/bin/bash
# CI: make sure tier 1 (the Fedora/RPM Fusion/NVIDIA part of the image, stage fedora-tier of the Containerfile) is
# published and current, rebuilding it only when something it depends on changed.
#
# Fingerprint (label org.oculus.tier1.intent on the published image), what we ask for:
#   fedora-bootc digest, the tier-1 section of the Containerfile, the Fedora packages the Oculus RPMs pull in (the
#   closure-probe stage's list, built here: a new Oculus package matters only if it needs something new from Fedora),
#   nvidia/*.sh it uses, kernel, NVIDIA driver and the Universal Blue akmods image digests. Names alone never notice a new Fedora version, so when the intent is unchanged the
#   published image is also asked what Fedora would change (dnf upgrade --assumeno): any pending transaction rebuilds.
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

# Tier-1 section: the fedora-tier stage, up to tier 2
section="$(awk '/^FROM base AS fedora-tier/{on=1} /^# TIER 2/{on=0} on' "$root/Containerfile")"
[ -n "$section" ] || { echo "cannot find the tier-1 section of the Containerfile" >&2; exit 1; }

build_args=(--build-arg "KERNEL_VERSION=$KERNEL_VERSION" --build-arg "NVIDIA_VERSION=$NVIDIA_VERSION"
            --build-arg "NVIDIA_AKMODS=${NVIDIA_AKMODS:?}" --build-arg "UBLUE_AKMODS=${UBLUE_AKMODS:?}")
# A tier rebuild below reuses these layers
podman build --pull=always --target closure-probe "${build_args[@]}" -t "$repo:probe" "$root" >&2
closure="$(podman run --rm "$repo:probe" cat /closure.txt)"
[ -n "$closure" ] || { echo "the closure probe listed nothing" >&2; exit 1; }

intent="$( { printf '%s\n' "$section" "$closure" "$BASE_DIGEST" "$KERNEL_VERSION" "$NVIDIA_VERSION" "${NVIDIA_AKMODS:?}" "${UBLUE_AKMODS:?}"
             cat "$root/drivers/install.sh"
             cat "$root/nvidia/pin-kernel.sh" "$root/nvidia/sync-kernel-pkgs.sh" "$root/nvidia/install-userspace.sh" "$root/nvidia/lib.sh" \
                "$root/nvidia/akmods-ublue.der" "$root/nvidia/oculus-module-signing.der"; } | fp)"
echo "tier 1 intent fingerprint: $intent" >&2

rebuild=1; reason="no published tier 1"
if [ "${FORCE:-}" = 1 ]; then reason="forced"
elif podman pull -q "$repo:$channel" >/dev/null 2>&1; then
    pub="$(label "$repo:$channel" org.oculus.tier1.intent)"
    if [ "$pub" != "$intent" ]; then reason="inputs changed ($pub -> $intent)"
    else
        # Same inputs: has Fedora (or a third-party repo enabled in the image) published newer packages? (The kernel is pinned.)
        out="$(podman run --rm -e LC_ALL=C "$repo:$channel" dnf -y --refresh upgrade --assumeno --exclude='kernel*' --exclude=python3-perf 2>&1 || true)"
        if grep -q 'Nothing to do' <<<"$out"; then rebuild=0
        elif grep -q 'Transaction Summary' <<<"$out"; then reason="Fedora has package updates"
        else echo "$out" | tail -20 >&2; echo "cannot tell whether tier 1 is current: refusing to guess" >&2; exit 1; fi
    fi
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
