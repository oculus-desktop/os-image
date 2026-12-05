#!/bin/bash
# Final-image step: install the prebuilt, signed kernel modules and NVIDIA's userspace driver stack.
# Usage: install-userspace.sh /path/to/build-output
set -euo pipefail
. "$(dirname "$0")/lib.sh"
out="${1:?build output dir}"
kver="$(cd /usr/lib/modules && echo *)"
[ "$(cat "$out/kernel-version")" = "$kver" ] || { echo "nvidia: modules were built for $(cat "$out/kernel-version"), image kernel is $kver" >&2; exit 1; }
nv="$(cat "$out/nvidia-version")"

nvidia_repo_add
trap nvidia_repo_remove EXIT
# nvidia-open is a metapackage that would pull dkms; install its parts instead. Everything is pinned to
# the exact version the kernel modules were built from. nvidia-settings is left out on purpose: the
# Displays panel and switcheroo-control cover what Oculus needs.
dnf -y install --setopt=install_weak_deps=False "$out"/oculus-nvidia-kmod-*.rpm \
    "nvidia-driver-3:$nv" "nvidia-driver-cuda-libs-3:$nv" "nvidia-driver-cuda-3:$nv" \
    "nvidia-persistenced-3:$nv" "nvidia-modprobe-3:$nv" libva-nvidia-driver
dnf clean all
nvidia_repo_remove; trap - EXIT

depmod -a "$kver"
modinfo -k "$kver" -F version nvidia | grep -qx "$nv" || { echo "nvidia: module version != $nv" >&2; exit 1; }
if [ "$(cat "$out/signed")" = true ]; then
    modinfo -k "$kver" -F signer nvidia | grep -q . || { echo "nvidia: module is not signed" >&2; exit 1; }
fi
mkdir -p /usr/share/oculus
# Public half of the module-signing key, for MOK enrollment (see /usr/libexec/oculus-nvidia-mok).
if [ "$(cat "$out/signed")" = true ]; then
    install -Dm644 /nvidia/oculus-module-signing.der /usr/share/oculus/secureboot/oculus-module-signing.der
fi
echo "$nv" > /usr/share/oculus/nvidia-version
printf '{"nvidia":"%s","kernel":"%s","modules_signed":%s,"nvidia_repo":"%s"}\n' \
    "$nv" "$kver" "$(cat "$out/signed")" "$(cat /run/oculus-nvidia-repo-url 2>/dev/null || true)" > /usr/share/oculus/versions.json
