#!/bin/bash
# oculus-xbox-firmware with a fake download: files that are not the expected ones are never installed.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/fw"
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && : > "$2"; shift; done\n' > "$tmp/bin/curl"
printf '#!/bin/sh\necho not-the-firmware\n' > "$tmp/bin/bsdtar"
chmod +x "$tmp/bin/"*
fail() { echo "FAIL: $1" >&2; exit 1; }
run() { PATH="$tmp/bin:$PATH" OCULUS_FIRMWARE_DIR="$tmp/fw" "$root/rootfs/usr/libexec/oculus-xbox-firmware" "$@" 2>/dev/null; }

if run download; then fail "installed files with the wrong checksum"; fi
[ -z "$(ls -A "$tmp/fw")" ] || fail "left files behind: $(ls -A "$tmp/fw")"

printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sha256sum"; chmod +x "$tmp/bin/sha256sum"
run download || fail "refused files that passed the check"
[ "$(cd "$tmp/fw" && echo *)" = "xone_dongle_02e6.bin xone_dongle_02f9.bin xone_dongle_02fe.bin xone_dongle_091e.bin" ] \
    || fail "installed: $(ls "$tmp/fw")"
if run; then fail "ran without an argument"; fi
echo "test-xbox-firmware: ok"
