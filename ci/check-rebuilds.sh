#!/bin/bash
# Fail the image build when Fedora has moved past one of Oculus' rebuilds of its packages (the specs marked REBUILD in
# oculus-desktop/packages, recognizable by ".oculusN" in the release). Without this the image would silently take
# Fedora's newer package and lose our patches, or build against an outdated library. Run while the Oculus repo is
# configured. Usage: check-rebuilds.sh [oculus-repo-id]
set -euo pipefail
repo="${1:-oculus-pantheon}"

# name epoch version release source-name, newest of each
query() {
    dnf -q repoquery --refresh --latest-limit=1 --arch="$(uname -m),noarch" \
        --queryformat '%{name} %{epoch} %{version} %{release} %{source_name}\n' "$@"
}
vercmp() { rpm --eval "%{lua:print(rpm.vercmp('$1', '$2'))}"; }
# Our releases are Fedora's plus ".oculusN": compare what is left without it and the dist tag
base() { sed -E 's/\.fc[0-9]+//; s/\.oculus[0-9]+//' <<<"$1"; }

ours="$(query --repo="$repo" | awk '$4 ~ /\.oculus[0-9]+/')"
[ -n "$ours" ] || { echo "check-rebuilds: no rebuilds found in repo $repo" >&2; exit 1; }
# shellcheck disable=SC2046
fedora="$(query --disable-repo="$repo" $(awk '{print $1}' <<<"$ours"))"
[ -n "$fedora" ] || { echo "check-rebuilds: Fedora's repos returned nothing" >&2; exit 1; }

failed=""
while read -r name epoch version release source; do
    # Installed copies must be our build
    installed="$(rpm -q --qf '%{version}-%{release}\n' "$name" 2>/dev/null)" || installed=""
    if [ -n "$installed" ] && ! grep -q '\.oculus[0-9]' <<<"$installed"; then
        echo "check-rebuilds: $name is installed as $installed, not the Oculus build $version-$release" >&2
        failed=1
    fi

    theirs="$(awk -v n="$name" '$1 == n' <<<"$fedora")"
    [ -n "$theirs" ] || continue
    read -r _ f_epoch f_version f_release _ <<<"$theirs"
    order="$(vercmp "$f_epoch" "$epoch")"
    [ "$order" != 0 ] || order="$(vercmp "$f_version" "$version")"
    [ "$order" != 0 ] || order="$(vercmp "$(base "$f_release")" "$(base "$release")")"
    if [ "$order" = 1 ]; then
        echo "check-rebuilds: Fedora has $name $f_version-$f_release, newer than the Oculus rebuild $version-$release." >&2
        echo "check-rebuilds: update specs/oculus-$source in oculus-desktop/packages and publish it." >&2
        failed=1
    fi
done <<<"$ours"

# One of our own components that takes a Fedora package's place says which version it stands for in its Provides. Fedora moving past it
# means fixes we do not have, which its Obsoletes would hide.
for pair in gnome-online-accounts:oculus-online-accounts; do
    name="${pair%:*}"; ours_pkg="${pair#*:}"
    stands_for="$(rpm -q --provides "$ours_pkg" | awk -v n="$name" '$1 == n && $2 == "=" {print $3; exit}')" || stands_for=""
    theirs="$(query --disable-repo="$repo" "$name" | awk -v n="$name" '$1 == n {print $3; exit}')"
    if [ -z "$stands_for" ] || [ -z "$theirs" ]; then
        echo "check-rebuilds: cannot compare $ours_pkg with Fedora's $name" >&2
        failed=1
    elif [ "$(vercmp "$theirs" "${stands_for%%-*}")" = 1 ]; then
        echo "check-rebuilds: Fedora has $name $theirs, newer than the ${stands_for%%-*} that $ours_pkg is built from." >&2
        echo "check-rebuilds: merge it into oculus-desktop/$ours_pkg and release it." >&2
        failed=1
    fi
done

[ -z "$failed" ] || exit 1
echo "check-rebuilds: $(awk '{print $5}' <<<"$ours" | sort -u | tr '\n' ' ')current"
