# Shared helpers for the NVIDIA build scripts (sourced, not executed).
# shellcheck shell=bash

# Official NVIDIA repo for Fedora. NVIDIA publishes a repo per Fedora release, but lags new releases: when
# fedora<N> has no driver yet, fall back to the newest earlier release that has one. The userspace RPMs
# are largely distro-independent and the open kernel modules are built from source against our own kernel.
NVIDIA_REPO_BASE="${NVIDIA_REPO_BASE:-https://developer.download.nvidia.com/compute/cuda/repos}"

nvidia_repo_url() {
    local rel start="${1:-$(rpm -E %fedora)}" n
    for n in $(seq "$start" -1 $((start - 3))); do
        rel="$NVIDIA_REPO_BASE/fedora$n/x86_64"
        if dnf -q repoquery --disablerepo='*' --repofrompath="oculus-nvidia-probe,$rel" \
               --setopt=oculus-nvidia-probe.gpgcheck=0 --available nvidia-open 2>/dev/null | grep -q .; then
            echo "$rel"
            return 0
        fi
        echo "nvidia: no driver packages in fedora$n repo" >&2
    done
    echo "nvidia: no NVIDIA driver repo found for Fedora $start or the 3 previous releases" >&2
    return 1
}

# Writes /etc/yum.repos.d/oculus-nvidia-build.repo (removed by nvidia_repo_remove).
nvidia_repo_add() {
    local url
    url="$(nvidia_repo_url)" || return 1
    # The signing key differs per release and rotates: take it from NVIDIA's own .repo file for that release.
    local rel key
    rel="$(sed -E 's#.*/(fedora[0-9]+)/.*#\1#' <<<"$url")"
    key="$(curl -fsSL "$url/cuda-$rel.repo" | sed -n 's/^gpgkey=//p' | head -n1)"
    [ -n "$key" ] || { echo "nvidia: cannot find the GPG key for $url" >&2; return 1; }
    printf '[oculus-nvidia]\nname=NVIDIA (build-time)\nbaseurl=%s\nenabled=1\ngpgcheck=1\nrepo_gpgcheck=0\ngpgkey=%s\nmodule_hotfixes=1\n' \
        "$url" "$key" > /etc/yum.repos.d/oculus-nvidia-build.repo
    echo "nvidia: using repo $url" >&2
    echo "$url" > /run/oculus-nvidia-repo-url
}

nvidia_repo_remove() { rm -f /etc/yum.repos.d/oculus-nvidia-build.repo; }

# Newest driver version in the repo, or the pinned $NVIDIA_VERSION (build arg) when set.
nvidia_version() {
    if [ -n "${NVIDIA_VERSION:-}" ]; then echo "$NVIDIA_VERSION"; return; fi
    dnf -q repoquery --disablerepo='*' --enablerepo=oculus-nvidia --available --latest-limit=1 \
        --qf '%{version}\n' nvidia-driver | sort -V | tail -n1
}

# kernel_full_version "7.0.4-200.fc45.x86_64" -> NEVRA pieces
kernel_vr() { local k="$1"; echo "${k%.*}"; }

# Install name-<vr> packages from the repos, falling back to Koji (Fedora keeps only the newest kernels in
# the updates repo, but every build stays in Koji; this is what makes a hold-back to an older kernel possible).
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
