#!/bin/sh
# Builds the upgrade image locally, carrying over what the published Oculus image says. It publishes nothing.
#   splash/build.sh [-t TAG] [-r FOLDER_OF_LOCAL_RPMS]
set -eu
cd "$(dirname "$0")/.."
tag=localhost/oculus-upgrade-splash
rpms=
while getopts t:r: option; do
    case $option in
        t) tag=$OPTARG ;;
        r) rpms=$OPTARG ;;
        *) exit 2 ;;
    esac
done
# The published Oculus image and the frozen driver's packages for its kernel, both pinned by digest
selected=$(GITHUB_OUTPUT=/dev/stdout splash/ci/select.sh)
value() { printf '%s\n' "$selected" | sed -n "s/^$1=//p"; }
oculus=$(value oculus_image)
akmods=$(value nvidia_akmods)
podman image exists "$oculus" || podman pull "$oculus"
podman image exists "$akmods" || podman pull "$akmods"
label() { podman image inspect --format "{{index .Labels \"$1\"}}" "$oculus"; }
set -- --build-arg "OCULUS_IMAGE=$oculus" --build-arg "NVIDIA_AKMODS=$akmods" \
    --build-arg "OCULUS_PROVIDES=$(label org.oculus.provides)" \
    --build-arg "KERNEL_VERSION=$(value kernel_version)" --build-arg "NVIDIA_VERSION=$(value nvidia_version)" \
    --label "org.oculus.upgrade.base=${oculus#*@}" \
    --label "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# The build cache does not look inside the folder: its contents go in as an argument, so new packages are installed
[ -z "$rpms" ] || set -- "$@" --build-context "localrpms=$rpms" \
    --build-arg "LOCAL_RPMS=$(cat "$rpms"/*.rpm | sha256sum | cut -c1-16)"
exec podman build --security-opt label=disable --timestamp 1 -f splash/Containerfile -t "$tag" "$@" .
