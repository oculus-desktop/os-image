#!/bin/bash
# ci/check-rebuilds.sh against a fake dnf and rpm database.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
# Version comparison needs rpm; CI's Ubuntu runner has none
if ! /usr/bin/rpm --eval '%{lua:print(rpm.vercmp("1","2"))}' 2>/dev/null | grep -qx -- -1; then
    exec podman run --rm -v "$root":/src:ro,z quay.io/fedora/fedora:45 /src/tests/test-rebuild-guard.sh
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/dnf" <<'FAKE'
#!/bin/bash
case "$*" in *--disable-repo=*) cat "$FAKE/fedora" ;; *) cat "$FAKE/ours" ;; esac
FAKE
cat > "$tmp/rpm" <<'FAKE'
#!/bin/bash
[ "$1" = --eval ] && exec /usr/bin/rpm "$@"
[ "$2" = --provides ] && { cat "$FAKE/provides"; exit; }
awk -v n="${@: -1}" '$1 == n { print $2; found = 1 } END { exit !found }' "$FAKE/installed"
FAKE
chmod +x "$tmp/dnf" "$tmp/rpm"
export FAKE="$tmp" PATH="$tmp:$PATH"

cat > "$tmp/ours" <<'LIST'
gvfs 0 1.62.0 4.oculus1.fc45 gvfs
rust-oo7-devel 0 0.7.3 1.oculus1.fc45 rust-oo7
oculus-gala 0 27.0 4.fc45 oculus-gala
LIST
printf 'gvfs 1.62.0-4.oculus1.fc45\n' > "$tmp/installed"
# Our package says which release of Fedora's package it stands for
printf 'gnome-online-accounts = 3.58.1-1.fc45\n' > "$tmp/provides"
goa=3.58.1

check() { "$root/ci/check-rebuilds.sh" > "$tmp/log" 2>&1; }
fedora() { printf 'gvfs 0 %s %s gvfs\nrust-oo7-devel 0 %s 1.fc45 rust-oo7\ngnome-online-accounts 0 %s 1.fc45 gnome-online-accounts\n' \
    "$1" "$2" "$3" "$goa" > "$tmp/fedora"; }
fail() { echo "FAIL: $1"; cat "$tmp/log"; exit 1; }

fedora 1.62.0 4.fc45 0.6.0; check || fail "same release as Fedora must pass"
fedora 1.60.0 9.fc45 0.6.0; check || fail "older Fedora version must pass"
fedora 1.62.0 4.1.fc45 0.6.0; ! check || fail "Fedora patch release must fail"
fedora 1.62.0 5.fc45 0.6.0; ! check || fail "newer Fedora release must fail"
grep -q 'specs/oculus-gvfs ' "$tmp/log" || fail "the message must name the spec"
fedora 1.62.0 4.fc45 0.8.0; ! check || fail "newer version of a package that is not installed must fail"
fedora 1.62.0 4.fc45 0.6.0; printf 'gvfs 1.62.0-4.fc45\n' > "$tmp/installed"; ! check || fail "installed Fedora build must fail"
printf 'gvfs 1.62.0-4.oculus1.fc45\n' > "$tmp/installed"
goa=3.58.2; fedora 1.62.0 4.fc45 0.6.0; ! check || fail "Fedora past what our package is built from must fail"
grep -q 'oculus-desktop/oculus-online-accounts' "$tmp/log" || fail "the message must name our repository"
goa=3.58.1; : > "$tmp/provides"; fedora 1.62.0 4.fc45 0.6.0; ! check || fail "a package that provides nothing must fail"
printf 'gnome-online-accounts = 3.58.1-1.fc45\n' > "$tmp/provides"
: > "$tmp/ours"; ! check || fail "an empty Oculus repo must fail"
echo "ok: rebuild guard"
