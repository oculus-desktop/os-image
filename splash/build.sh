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
oculus=${OCULUS_IMAGE:-ghcr.io/oculus-desktop/os-image:latest}
podman image exists "$oculus" || podman pull "$oculus"
label() { podman image inspect --format "{{index .Labels \"$1\"}}" "$oculus"; }
# The image takes Oculus Desktop's kernel folder, so the driver packages are the ones built for that kernel
kernel=$(label org.oculus.kernel.version)
akmods=${NVIDIA_AKMODS:-ghcr.io/ublue-os/akmods-nvidia-open:main-45-$kernel}
podman image exists "$akmods" || podman pull "$akmods"
set -- --build-arg "OCULUS_IMAGE=$oculus" --build-arg "NVIDIA_AKMODS=$akmods" \
    --build-arg "OCULUS_PROVIDES=$(label org.oculus.provides)" \
    --build-arg "KERNEL_VERSION=$kernel" --build-arg "NVIDIA_VERSION=$(label org.oculus.nvidia.version)"
# The build cache does not look inside the folder: its contents go in as an argument, so new packages are installed
[ -z "$rpms" ] || set -- "$@" --build-context "localrpms=$rpms" \
    --build-arg "LOCAL_RPMS=$(cat "$rpms"/*.rpm | sha256sum | cut -c1-16)"
exec podman build --security-opt label=disable --timestamp 1 -f splash/Containerfile -t "$tag" "$@" .
