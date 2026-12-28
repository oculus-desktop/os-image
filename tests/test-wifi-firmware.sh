#!/bin/bash
# Guards against dropping the Wi-Fi firmware packages (Fedora's linux-firmware is a metapackage; the vendor
# firmware is only a weak dependency, so without these the Wi-Fi card is not detected, e.g. Intel AX211).
# Checks the image's package list and the live ISO's Containerfile. Usage: test-wifi-firmware.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
files="$here/../packages/fedora.list $here/../../installer/live/Containerfile"
pkgs="iwlwifi-mvm-firmware iwlwifi-mld-firmware iwlbluetooth-firmware realtek-firmware mt7xxx-firmware"
for f in $files; do
    for p in $pkgs; do
        grep -qE "(^|[[:space:]])$p([[:space:]\\]|$)" "$f" || { echo "FAIL: $p missing in $f" >&2; exit 1; }
    done
done
echo "PASS"
