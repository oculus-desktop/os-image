#!/bin/bash
# Build stage: compile NVIDIA's open kernel modules against the image kernel, sign them, and wrap them in
# an RPM (oculus-nvidia-kmod) that provides nvidia-kmod, so the userspace RPMs install in the final image
# without dkms, gcc or kernel-devel. Output: /out/oculus-nvidia-kmod-*.rpm and /out/nvidia-version.
# Usage: build-modules.sh   (env: NVIDIA_VERSION optional pin, ALLOW_UNSIGNED=1 for local builds)
# Secret: /run/secrets/module-signing-key (PEM private key); certificate: /nvidia/oculus-module-signing.der
set -euo pipefail
. "$(dirname "$0")/lib.sh"

kver="$(cd /usr/lib/modules && echo *)"
vr="$(kernel_vr "$kver")"
mkdir -p /out

nvidia_repo_add
nv="$(nvidia_version)"
[ -n "$nv" ] || { echo "nvidia: could not determine the driver version" >&2; exit 1; }
echo "nvidia: building open kernel modules $nv for $kver" >&2

dnf -y install --setopt=install_weak_deps=False dkms gcc gcc-c++ make elfutils-libelf-devel \
    kmod openssl rpm-build binutils
kernel_install "$vr" "$(uname -m)" kernel-devel
dnf -y install --setopt=install_weak_deps=False "kmod-nvidia-open-dkms-3:$nv"

src="/usr/src/nvidia-$nv"
[ -f "$src/dkms.conf" ] || src="$(ls -d /usr/src/nvidia*-"$nv" | head -n1)"
name="$(sed -n 's/^PACKAGE_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$src/dkms.conf" | head -n1)"
[ -n "$name" ] || name="$(basename "$src" | sed "s/-$nv\$//")"
dkms build -m "$name" -v "$nv" -k "$kver" --kernelsourcedir "/usr/src/kernels/$kver"

modroot="/var/lib/dkms/$name/$nv/$kver/$(uname -m)/module"
stage=/tmp/kmod-root/usr/lib/modules/$kver/extra/nvidia
mkdir -p "$stage"
find "$modroot" -name '*.ko*' | while read -r m; do
    case "$m" in
      *.ko.xz) xz -dc "$m" > "$stage/$(basename "${m%.xz}")" ;;
      *.ko.zst) zstd -dcq "$m" > "$stage/$(basename "${m%.zst}")" ;;
      *) cp "$m" "$stage/" ;;
    esac
done
ls "$stage"/nvidia.ko >/dev/null   # core module must exist

signed=false
if [ -r /run/secrets/module-signing-key ] && [ -r /nvidia/oculus-module-signing.der ]; then
    for m in "$stage"/*.ko; do
        strip --strip-debug "$m"
        "/usr/src/kernels/$kver/scripts/sign-file" sha256 /run/secrets/module-signing-key \
            /nvidia/oculus-module-signing.der "$m"
    done
    signed=true
elif [ "${ALLOW_UNSIGNED:-}" != 1 ]; then
    echo "nvidia: module signing key/cert missing. Set up the key (nvidia/README.md) or build with ALLOW_UNSIGNED=1" >&2
    exit 1
fi
echo "$signed" > /out/signed

cat > /tmp/oculus-nvidia-kmod.spec <<SPEC
Name:           oculus-nvidia-kmod
Version:        $nv
Release:        1
Summary:        NVIDIA open kernel modules for the Oculus image kernel $kver
License:        GPL-2.0-only AND MIT
BuildArch:      $(uname -m)
Provides:       nvidia-kmod = 3:$nv
Provides:       nvidia-kmod = $nv
AutoReqProv:    no
%description
Open kernel modules built from NVIDIA's source against $kver and signed with the Oculus module key.
%install
cp -a /tmp/kmod-root/. %{buildroot}/
%files
/usr/lib/modules/$kver/extra/nvidia
%global __os_install_post %{nil}
%global debug_package %{nil}
SPEC
mkdir -p /tmp/rpmbuild
rpmbuild -bb --define "_topdir /tmp/rpmbuild" --define "_rpmdir /out" --define '_build_id_links none' /tmp/oculus-nvidia-kmod.spec
find /out -name '*.rpm' -exec mv {} /out/ \; ; find /out -mindepth 1 -type d -empty -delete
echo "$nv" > /out/nvidia-version
echo "$kver" > /out/kernel-version
ls -l /out >&2
