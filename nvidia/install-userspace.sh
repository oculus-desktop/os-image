#!/bin/bash
# Final-image step: install Universal Blue's prebuilt, ublue-signed NVIDIA kernel modules and the matching
# userspace driver stack, all from the akmods-nvidia-open image (no NVIDIA or negativo17 repo needed; the one extra package comes from our own repo).
# Usage: install-userspace.sh /path/to/akmods/rpms     (the image's /rpms)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
rpms="${1:?akmods rpms dir}"
kver="$(cd /usr/lib/modules && echo *)"
[ "$(akmods_kernel "$rpms")" = "$kver" ] || { echo "nvidia: akmods were built for $(akmods_kernel "$rpms"), image kernel is $kver" >&2; exit 1; }

kmod="$(find "$rpms/kmods" -maxdepth 1 -name 'kmod-nvidia-*.rpm')"
nv="$(rpm -qp --qf '%{VERSION}\n' "$kmod")"
# The userspace stack: what nvidia-install.sh of ublue installs, minus what Oculus does not use. nvidia-settings is
# left out on purpose (the Displays panel and switcheroo-control cover what Oculus needs), and so are the i686
# libraries, the X.org driver, nvidia-xconfig, the XNVCtrl library and the framebuffer-capture library.
pkgs=()
for n in nvidia-driver nvidia-driver-libs nvidia-driver-common nvidia-driver-cuda nvidia-driver-cuda-libs \
         nvidia-kmod-common nvidia-persistenced nvidia-modprobe; do
    f="$(find "$rpms/nvidia" -maxdepth 1 -name "$n-[0-9]*" \( -name '*.x86_64.rpm' -o -name '*.noarch.rpm' \))"
    [ "$(wc -l <<<"$f")" = 1 ] && [ -n "$f" ] || { echo "nvidia: need exactly one $n RPM in $rpms/nvidia, found: $f" >&2; exit 1; }
    [ "$(rpm -qp --qf '%{VERSION}' "$f")" = "$nv" ] || { echo "nvidia: $f is not driver $nv" >&2; exit 1; }
    pkgs+=("$f")
done
# nvidia-kmod-common requires nvidia-driver-selinux (the SELinux policy for the driver), which Universal Blue's image
# does not carry. We build it ourselves from negativo17's spec (packages: specs/oculus-nvidia-driver-selinux), so no
# build depends on negativo17.org. The Containerfile has written the Oculus package repo (/etc/yum.repos.d/oculus-pantheon.repo,
# signature checks on); only that package (it has its own version, not the driver version) and libcublas (loaded by
# CTranslate2 when dictation first uses the GPU; Fedora has no CUDA libraries, ours is built from negativo17's spec) are
# allowed from it here, and the repo file is removed again.
repo=/etc/yum.repos.d/oculus-pantheon.repo
[ -f "$repo" ] || { echo "nvidia: $repo is missing (the Containerfile writes it)" >&2; exit 1; }
echo 'includepkgs=nvidia-driver-selinux,libcublas' >> "$repo"
trap 'rm -f /etc/yum.repos.d/oculus-pantheon.repo' EXIT
dnf -y install --setopt=install_weak_deps=False "$kmod" "${pkgs[@]}" nvidia-driver-selinux libva-nvidia-driver libcublas
rm -f "$repo"; trap - EXIT
dnf clean all

depmod -a "$kver"
modinfo -k "$kver" -F version nvidia | grep -qx "$nv" || { echo "nvidia: module version != $nv" >&2; exit 1; }
modinfo -k "$kver" -F signer nvidia | grep -qx 'ublue kernel' || { echo "nvidia: module is not signed by Universal Blue" >&2; exit 1; }
# The module's signature must name the vendored certificate (the kernel matches sig_key to the cert serial).
want_key="$(openssl x509 -inform der -in /nvidia/akmods-ublue.der -noout -serial | sed 's/^serial=//')"
got_key="$(modinfo -k "$kver" -F sig_key nvidia | tr -d ':' | tr a-f A-F)"
[ "$want_key" = "$got_key" ] || { echo "nvidia: module signing key $got_key is not /nvidia/akmods-ublue.der ($want_key)" >&2; exit 1; }
mkdir -p /usr/share/oculus
# Public half of Universal Blue's module-signing key, for MOK enrollment (see /usr/libexec/oculus-nvidia-mok).
install -Dm644 /nvidia/akmods-ublue.der /usr/share/oculus/secureboot/akmods-ublue.der
# The retired Oculus key: kept only so oculus-nvidia-mok can remove it from machines that enrolled it.
install -Dm644 /nvidia/oculus-module-signing.der /usr/share/oculus/secureboot/legacy/oculus-module-signing.der
echo "$nv" > /usr/share/oculus/nvidia-version
printf '{"nvidia":"%s","kernel":"%s","modules_signed":true,"signer":"ublue kernel","source":"ublue-os/akmods-nvidia-open"}\n' \
    "$nv" "$kver" > /usr/share/oculus/versions.json
