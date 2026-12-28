#!/bin/bash
# Checks rootfs/usr/share/oculus/required-packages.txt against a built image (default: localhost/oculus-os-image)
# and against the packages/ component list. Usage: test-default-packages.sh [image]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
list="$here/../rootfs/usr/share/oculus/required-packages.txt"
lists="$here/../packages"
fail() { echo "FAIL: $*" >&2; exit 1; }

pkgs=$(grep -vE '^\s*(#|$)' "$list")
[ -n "$pkgs" ] || fail "required-packages.txt is empty"
dups=$(echo "$pkgs" | sort | uniq -d)
[ -z "$dups" ] || fail "duplicate entries: $dups"

# Every required package must be installed by name.
for p in $pkgs; do
    grep -qxF "$p" "$lists"/fedora.list "$lists"/oculus.list && continue
    # mise and the AWS plugin come from outside those repos, named on the Containerfile's install line
    grep -E 'dnf -y install .*oculus\.list' "$here/../Containerfile" | grep -qE "[ /]$p([ .]|$)" \
        || fail "$p is required but not installed"
done

# Optional: verify against a built image when podman and the image are available.
image=${1:-localhost/oculus-os-image}
if command -v podman >/dev/null && podman image exists "$image" 2>/dev/null; then
    for p in $pkgs; do
        podman run --rm "$image" rpm -q --quiet "$p" || fail "$p missing in $image"
    done
    echo "image check ok ($image)"
else
    echo "skip image check (no podman image $image)"
fi
echo "PASS"
