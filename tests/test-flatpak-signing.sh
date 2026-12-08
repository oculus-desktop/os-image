#!/bin/bash
# The Oculus Apps remote checks signatures, on new installations and (oculus-flatpak-signing) existing ones.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root="$here/../rootfs"
fail() { echo "FAIL: $*" >&2; exit 1; }
repo="$root/etc/flatpak/remotes.d/oculus.flatpakrepo"
key="$root/usr/share/oculus/oculus-apps.gpg"
script="$root/usr/libexec/oculus-flatpak-signing"

[ "$(sed -n 's/^GPGKey=//p' "$repo" | base64 -d | sha256sum)" = "$(sha256sum < "$key")" ] || fail "remote file and shipped key differ"
grep -qx 'SignatureLookaside=https://flatpakrepo.oculusdesktop.com/sigs' "$repo" || fail "remote file lacks the signature lookaside"
bash -n "$script" && [ -x "$script" ] || fail "oculus-flatpak-signing is not a runnable script"
grep -qx 'enable oculus-flatpak-signing.service' "$root/usr/lib/systemd/system-preset/80-oculus.preset" || fail "service not enabled"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/flatpak" <<'STUB'
#!/bin/sh
case "$1" in
    remotes) printf 'oculus\t%s\n' "$STUB_URL" ;;
    *) echo "$*" >> "$STUB_LOG" ;;
esac
STUB
chmod +x "$tmp/flatpak"
run() { STUB_URL=$1 STUB_LOG="$tmp/log" FLATPAK="$tmp/flatpak" OCULUS_APPS_KEY="$key" "$script"; }
run oci+https://flatpakrepo.oculusdesktop.com || fail "script failed"
grep -q "^remote-modify --system --gpg-verify --gpg-import=$key --signature-lookaside=https://flatpakrepo.oculusdesktop.com/sigs oculus$" "$tmp/log" ||
    fail "the remote was not updated: $(cat "$tmp/log" 2>/dev/null)"
rm "$tmp/log"
run oci+https://mirror.example.org || fail "script failed for another URL"
[ ! -e "$tmp/log" ] || fail "a remote pointed elsewhere must be left alone"
echo PASS
