#!/bin/bash
# Pin the image to exactly one kernel. Usage: pin-kernel.sh [KERNEL_VERSION]
#   KERNEL_VERSION is the /usr/lib/modules name, for example 7.0.4-200.fc45.x86_64.
#   Empty keeps whatever the base image ships. Either way, exactly one kernel must remain, because the
#   Containerfile (dracut) and the NVIDIA build locate it with `ls /usr/lib/modules`.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

want="${1:-}"
have="$(cd /usr/lib/modules && echo *)"
arch="$(uname -m)"

if [ -n "$want" ] && [ "$want" != "$have" ]; then
    vr="$(kernel_vr "$want")"
    pkgs="$(rpm -qa --qf '%{NAME}\n' 'kernel' 'kernel-core' 'kernel-modules' 'kernel-modules-core' 'kernel-modules-extra' | sort -u | tr '\n' ' ')"
    echo "kernel: base ships $have, pinning to $want ($pkgs)" >&2
    # shellcheck disable=SC2086
    kernel_install "$vr" "$arch" $pkgs
    # Drop every other kernel build (installonly keeps old ones). The base image's kernel is not the
    # running kernel here, so the protection must be switched off.
    old="$(rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' $pkgs | grep -v -F -- "-$vr.$arch" || true)"
    [ -z "$old" ] || dnf -y remove --setopt=protect_running_kernel=False $old
    dnf clean all
fi

n="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d | wc -l)"
[ "$n" = 1 ] || { echo "kernel: expected exactly one kernel in /usr/lib/modules, found $n" >&2; exit 1; }
got="$(cd /usr/lib/modules && echo *)"
if [ -n "$want" ] && [ "$got" != "$want" ]; then
    echo "kernel: wanted $want but the image has $got" >&2; exit 1
fi
echo "kernel: image kernel is $got" >&2
