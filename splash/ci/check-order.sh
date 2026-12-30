#!/bin/bash
# The publish order of orbylis/docs ADR 0059: the upgrade image goes out only when what it downloads is there. Fails,
# saying everything that is missing, unless
#   - the Orbylis Desktop image is published and signed with the key the upgrade image trusts,
#   - it has what finishes the upgrade (the migration tool, and a login screen that shows it),
#   - the Orbylis Flatpak remote has the NVIDIA extensions for its driver.
#
# Env: ORBYLIS_IMAGE, FLATPAK_INDEX, KEYS (folder of the public keys), GREETER_RELEASE, MIGRATE_RELEASE
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
image=${ORBYLIS_IMAGE:-ghcr.io/orbylis/os-image:27.0}
index=${FLATPAK_INDEX:-https://flatpak.orbylis.org/27.0/index/static}
keys=${KEYS:-$here/../rootfs/usr/share/orbylis/keys}
# The first orbylis-greeter that shows a person's move
greeter=${GREETER_RELEASE:-24}
# The first orbylis-migrate that removes the replaced apps, and upgrades a full startup partition
migrate=${MIGRATE_RELEASE:-22}
missing=0

missing() { echo "not ready: $*" >&2; missing=1; }

info=$(skopeo inspect --no-tags "docker://$image") || { missing "$image is not published"; exit 1; }
digest=$(jq -r .Digest <<<"$info")
pinned=${image%:*}@$digest

cosign verify --key "$keys/orbylis-os.pub" "$pinned" >/dev/null 2>&1 \
    || cosign verify --key "$keys/orbylis-os-backup.pub" "$pinned" >/dev/null 2>&1 \
    || missing "$pinned is not signed with a key the upgrade image trusts"

packages=$(jq -r '.Labels["org.orbylis.packages"] // empty' <<<"$info" | base64 -d | gunzip) || packages=
for name in orbylis-migrate orbylis-upgrade; do
    grep -q "^$name " <<<"$packages" || missing "$image has no $name"
done
release=$(sed -n 's/^orbylis-migrate [0-9.]*-\([0-9]*\).*/\1/p' <<<"$packages" | head -1)
[ -z "$release" ] || [ "$release" -ge "$migrate" ] \
    || missing "$image has orbylis-migrate release $release, not $migrate or later"
release=$(sed -n 's/^orbylis-greeter [0-9.]*-\([0-9]*\).*/\1/p' <<<"$packages" | head -1)
[ -n "$release" ] && [ "$release" -ge "$greeter" ] \
    || missing "$image has orbylis-greeter release ${release:-none}, not $greeter or later"

nvidia=$(jq -r '.Labels["org.orbylis.nvidia.version"] // empty' <<<"$info")
if [ -z "$nvidia" ]; then
    missing "$image does not say what NVIDIA driver it has"
else
    url=$index
    # A query string gets past the CDN's cached copy
    case $url in http*) url="$url?t=$(date +%s)" ;; esac
    if json=$(curl -fsSL --retry 3 "$url"); then
        for arch in GL GL32; do
            ref=runtime/org.fedoraproject.Platform.$arch.nvidia-${nvidia//./-}/
            jq -e --arg ref "$ref" 'any(.Results[].Images[]?.Labels["org.flatpak.ref"] // empty; startswith($ref))' \
                <<<"$json" >/dev/null || missing "the Flatpak remote has no $arch extension for NVIDIA $nvidia"
        done
    else
        missing "cannot read the Flatpak remote's index"
    fi
fi

[ "$missing" = 0 ] || exit 1
echo "ready: $pinned"
