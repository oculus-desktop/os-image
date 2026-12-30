#!/bin/bash
# nvidia/ci-select.sh picks the newest kernel that both Universal Blue akmods images have. skopeo and podman are
# stand-ins: $STATE holds one file per tag, named <repo>_<tag>, with the kernel that tag was built for.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat >"$tmp/bin/skopeo" <<'P'
#!/bin/bash
ref="${!#}"; ref="${ref#docker://ghcr.io/}"
case "$ref" in
    ublue-os/*) ref="${ref#ublue-os/}" ;;
    oculus-desktop/akmods*) ref="mirror-${ref#oculus-desktop/}" ;;
    *) exit 1 ;; # no published image of our own
esac
file="$STATE/${ref/:/_}"
[ -f "$file" ] || { echo "manifest unknown" >&2; exit 1; }
kernel="$(cat "$file")"
if [[ " $* " == *" --format "* ]]; then echo "sha256:$ref"; exit; fi
jq -n --arg d "sha256:$ref" --arg k "$kernel" \
    '{Digest: $d, Labels: {"ostree.linux": $k,
      "io.github.ublue-os.akmods.fingerprint-inputs": ({nvidia_akmod_evr: ("3:" + ($k | split("-")[0]) + "-1.fc45")} | tojson)}}'
P
cat >"$tmp/bin/podman" <<'P'
#!/bin/bash
case "$1" in
    image) echo sha256:base ;;
    run) echo "7.3.11-300.fc45.$(uname -m)" ;;
esac
P
chmod +x "$tmp/bin/skopeo" "$tmp/bin/podman"

old="7.3.10-300.fc45.x86_64"; new="7.3.11-300.fc45.x86_64"
tag() { echo "$3" >"$tmp/state/$1_$2"; } # repo tag kernel
reset() { # both images built for $old
    rm -rf "$tmp/state"; mkdir "$tmp/state"
    for repo in akmods akmods-nvidia-open; do tag "$repo" main-45 "$old"; tag "$repo" "main-45-$old" "$old"; done
}
cp "$root/nvidia/ci-select.sh" "$root/nvidia/lib.sh" "$tmp/"
echo 7.3.10 >"$tmp/frozen-driver" # the stand-in's "driver" is its kernel's version
run() { STATE="$tmp/state" PATH="$tmp/bin:$PATH" GITHUB_OUTPUT=/dev/stdout "$tmp/ci-select.sh" example 2>"$tmp/log"; }
expect() { grep -qxF "$1" <<<"$2" || { echo "FAIL: expected '$1' in:"; echo "$2"; cat "$tmp/log"; exit 1; }; }
publish() { tag "$1" main-45 "$new"; tag "$1" "main-45-$new" "$new"; }

echo 7.3.11 >"$tmp/frozen-driver"
reset; publish akmods; publish akmods-nvidia-open
out="$(run)"
expect "frozen=false" "$out"
expect "kernel_version=$new" "$out"
expect "held_back=false" "$out"
expect "nvidia_akmods=ghcr.io/ublue-os/akmods-nvidia-open@sha256:akmods-nvidia-open:main-45" "$out"
expect "ublue_akmods=ghcr.io/ublue-os/akmods@sha256:akmods:main-45-$new" "$out"

# Universal Blue has moved to another driver: our copy of the frozen one is used
echo 7.3.10 >"$tmp/frozen-driver"
reset; publish akmods; publish akmods-nvidia-open
tag mirror-akmods-nvidia-open frozen-7.3.10 "$old"; tag mirror-akmods frozen-7.3.10 "$old"
out="$(run)"
expect "frozen=true" "$out"
expect "held_back=false" "$out"
expect "kernel_version=$old" "$out"
expect "nvidia_akmods=ghcr.io/oculus-desktop/akmods-nvidia-open@sha256:mirror-akmods-nvidia-open:frozen-7.3.10" "$out"
expect "ublue_akmods=ghcr.io/oculus-desktop/akmods@sha256:mirror-akmods:frozen-7.3.10" "$out"

# Only the NVIDIA image was built for the new kernel
reset; publish akmods-nvidia-open
out="$(run)"
expect "kernel_version=$old" "$out"
expect "nvidia_version=7.3.10" "$out"
expect "held_back=true" "$out"
expect "nvidia_akmods=ghcr.io/ublue-os/akmods-nvidia-open@sha256:akmods-nvidia-open:main-45-$old" "$out"
expect "ublue_akmods=ghcr.io/ublue-os/akmods@sha256:akmods:main-45-$old" "$out"

# Only the hardware image was built for it
reset; publish akmods
out="$(run)"
expect "kernel_version=$old" "$out"
expect "ublue_akmods=ghcr.io/ublue-os/akmods@sha256:akmods:main-45-$old" "$out"

# No kernel has both
reset; publish akmods-nvidia-open; rm "$tmp/state/akmods-nvidia-open_main-45-$old"
if out="$(run)"; then echo "FAIL: selected a kernel only one image has:"; echo "$out"; exit 1; fi

echo "ok: the kernel is the newest one both akmods images have"
