# Shared helpers for the NVIDIA scripts (sourced, not executed).
# shellcheck shell=bash

# The kernel the Universal Blue kmod RPM was built for, from its file name
# (kmod-nvidia-<kernel>-<driver>-<release>.rpm) and verified against its kernel-uname-r requirement.
akmods_kernel() {
    local dir="$1" rpmf n req
    n="$(find "$dir/kmods" -maxdepth 1 -name 'kmod-nvidia-*.rpm' | wc -l)"
    [ "$n" = 1 ] || { echo "nvidia: expected exactly one kmod-nvidia RPM in $dir/kmods, found $n" >&2; return 1; }
    rpmf="$(find "$dir/kmods" -maxdepth 1 -name 'kmod-nvidia-*.rpm')"
    req="$(rpm -qp --requires "$rpmf" 2>/dev/null | sed -n 's/^kernel-uname-r = //p')"
    [ -n "$req" ] || { echo "nvidia: $rpmf has no kernel-uname-r requirement" >&2; return 1; }
    echo "$req"
}

# kernel_full_version "7.0.4-200.fc45.x86_64" -> NEVRA pieces
kernel_vr() { local k="$1"; echo "${k%.*}"; }

# Install name-<vr> packages from the repos, falling back to Koji (Fedora keeps only the newest kernels in
# the updates repo, but every build stays in Koji; this is what makes pinning to ublue's kernel possible when
# Fedora has already moved on).
kernel_install() {
    local vr="$1" arch="$2"; shift 2
    local ver="${vr%%-*}" rel="${vr#*-}" tmp pkgs=() name
    if dnf -y install --allowerasing "${@/%/-$vr}" 2>/dev/null; then return 0; fi
    echo "kernel: $vr not in the enabled repos, fetching from Koji" >&2
    tmp="$(mktemp -d)"
    for name in "$@"; do
        curl -fsSL --retry 3 -o "$tmp/$name.rpm" \
            "https://kojipkgs.fedoraproject.org/packages/kernel/$ver/$rel/$arch/$name-$vr.$arch.rpm" || return 1
        pkgs+=("$tmp/$name.rpm")
    done
    dnf -y install --allowerasing "${pkgs[@]}"
    rm -rf "$tmp"
}
