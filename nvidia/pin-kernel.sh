#!/bin/bash
# Pin the image to exactly one kernel: the one Universal Blue's NVIDIA kmod was built for.
# Usage: pin-kernel.sh <akmods-rpms-dir> [KERNEL_VERSION]
#   <akmods-rpms-dir> is /rpms of the akmods-nvidia-open image. The kernel is read from its kmod RPM.
#   KERNEL_VERSION (the /usr/lib/modules name, for example 7.3.8-300.fc45.x86_64) is optional; when given it must
#   equal that kernel. Exactly one kernel must remain, because the Containerfile (dracut) and the NVIDIA install
#   locate it with `ls /usr/lib/modules`.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

akmods="${1:?akmods rpms dir}"
want="$(akmods_kernel "$akmods")"
[ -z "${2:-}" ] || [ "$2" = "$want" ] || { echo "kernel: KERNEL_VERSION $2 is not the kernel of the NVIDIA akmods ($want)" >&2; exit 1; }
have="$(cd /usr/lib/modules && echo *)"
arch="$(uname -m)"

# Every package built from the kernel source RPM moves together (kernel-tools and kernel-tools-libs included, not
# just the ones that carry modules), and the check runs even when the base already ships the wanted kernel.
if [ -n "$want" ]; then
    vr="$(kernel_vr "$want")"
    if [ -n "$(kernel_mismatched "$vr")" ]; then
        pkgs="$(kernel_pkgs | tr '\n' ' ')"
        echo "kernel: base ships $have, pinning to $want ($pkgs)" >&2
        # shellcheck disable=SC2086
        kernel_install "$vr" "$arch" $pkgs
        # Drop every other kernel build (installonly keeps old ones). The base image's kernel is not the
        # running kernel here, so the protection must be switched off.
        old="$(kernel_mismatched "$vr")"
        # shellcheck disable=SC2086
        [ -z "$old" ] || dnf -y remove --setopt=protect_running_kernel=False $old
        dnf clean all
    fi
    left="$(kernel_mismatched "$vr")"
    [ -z "$left" ] || { echo "kernel: packages not on $vr: $left" >&2; exit 1; }
fi

n="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d | wc -l)"
[ "$n" = 1 ] || { echo "kernel: expected exactly one kernel in /usr/lib/modules, found $n" >&2; exit 1; }
got="$(cd /usr/lib/modules && echo *)"
if [ -n "$want" ] && [ "$got" != "$want" ]; then
    echo "kernel: wanted $want but the image has $got" >&2; exit 1
fi
echo "kernel: image kernel is $got" >&2
