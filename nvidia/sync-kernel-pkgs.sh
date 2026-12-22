#!/bin/bash
# Last tier 1 step: put every package built from the kernel source RPM (python3-perf, kernel-tools, ...) back on the
# image kernel's version. Pinning the kernel only helps the packages installed at that point; a later `dnf install`
# pulls such a package in at Fedora's newest build when something depends on it, which mixes kernel versions.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

kver="$(cd /usr/lib/modules && echo *)"
vr="$(kernel_vr "$kver")"
arch="$(uname -m)"
names="$(kernel_mismatched "$vr" | sed -E 's/-[^-]+-[^-]+$//' | sort -u | tr '\n' ' ')"
if [ -n "$names" ]; then
    echo "kernel: moving ${names}to $vr" >&2
    # shellcheck disable=SC2086
    kernel_install "$vr" "$arch" $names
    dnf clean all
fi
left="$(kernel_mismatched "$vr")"
[ -z "$left" ] || { echo "kernel: packages not on $vr: $left" >&2; exit 1; }
echo "kernel: every kernel package is on $vr" >&2
