#!/bin/bash
# The upgrade image's packages. Usage: install.sh <akmods /rpms>, with the Orbylis package repository at /orbylis and
# any RPMs not yet published at /localrpms.
set -euo pipefail
. /nvidia/lib.sh
rpms="${1:?akmods rpms dir}"
kver="$(cd /usr/lib/modules && echo *)"

kmod="$(find "$rpms/kmods" -maxdepth 1 -name 'kmod-nvidia-*.rpm')"
nv="$(rpm -qp --qf '%{VERSION}\n' "$kmod")"
drivers=()
# nvidia-driver-libs needs libcuda, so the driver's CUDA library comes too; its tools and cuBLAS stay out
for name in nvidia-driver nvidia-driver-libs nvidia-driver-common nvidia-driver-cuda-libs nvidia-kmod-common \
            nvidia-modprobe nvidia-persistenced; do
    file="$(find "$rpms/nvidia" -maxdepth 1 -name "$name-[0-9]*" \( -name '*.x86_64.rpm' -o -name '*.noarch.rpm' \))"
    [ -f "$file" ] || { echo "nvidia: no $name in $rpms/nvidia" >&2; exit 1; }
    drivers+=("$file")
done

cat > /etc/yum.repos.d/orbylis.repo <<REPO
[orbylis]
name=Orbylis (build-time)
baseurl=file:///orbylis
includepkgs=orbylis-upgrade,orbylis-migrate,orbylis-granite,orbylis-icons,orbylis-stylesheet,nvidia-driver-selinux
gpgcheck=1
repo_gpgcheck=1
gpgkey=file:///splash/rootfs/usr/share/orbylis/keys/orbylis-packages.gpg
REPO
local_rpms=()
for file in /localrpms/*.rpm; do
    [ -f "$file" ] && local_rpms+=("$file")
done
upgrade=(orbylis-upgrade)
[ ${#local_rpms[@]} = 0 ] || upgrade=("${local_rpms[@]}")

dnf -y install --setopt=install_weak_deps=False \
    "$kmod" "${drivers[@]}" nvidia-driver-selinux \
    "${upgrade[@]}" orbylis-stylesheet orbylis-icons rsms-inter-fonts \
    greetd greetd-selinux mutter dbus-daemon polkit flatpak skopeo systemd-resolved \
    NetworkManager-wifi NetworkManager-wwan wpa_supplicant linux-firmware iwlwifi-mvm-firmware \
    iwlwifi-mld-firmware iwlwifi-dvm-firmware realtek-firmware mt7xxx-firmware atheros-firmware brcmfmac-firmware \
    plymouth plymouth-plugin-two-step plymouth-scripts cryptsetup tpm2-tss
rm /etc/yum.repos.d/orbylis.repo
dnf clean all

depmod -a "$kver"
modinfo -k "$kver" -F signer nvidia | grep -qx 'ublue kernel'
install -Dm644 /nvidia/akmods-ublue.der /usr/share/oculus/secureboot/akmods-ublue.der
echo "$nv" > /usr/share/oculus/nvidia-version
/nvidia/sync-kernel-pkgs.sh
