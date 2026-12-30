#!/bin/bash
# Tier 1 step: install the gaming hardware modules Universal Blue prebuilds for the stock Fedora kernel
# (ghcr.io/ublue-os/akmods, signed with their key like the NVIDIA modules), with their udev rules.
# Usage: install.sh /path/to/akmods/rpms     (the image's /rpms)
set -euo pipefail
rpms="${1:?akmods rpms dir}"
kver="$(cd /usr/lib/modules && echo *)"
fail() { echo "drivers: $*" >&2; exit 1; }

# one <dir> <glob>: the single RPM matching, so a missing or doubled package stops the build (Universal Blue's
# openrazer build skips itself quietly when its repository lacks a package)
one() {
    local f
    f="$(find "$rpms/$1" -maxdepth 1 -name "$2")"
    [ -n "$f" ] && [ "$(wc -l <<<"$f")" = 1 ] || fail "need exactly one $2 in $rpms/$1, found: $f"
    echo "$f"
}

# wl (Broadcom) is left out: its package disables the in-kernel Broadcom drivers
pkgs=()
for m in openrazer v4l2loopback xone xpadneo; do
    f="$(one kmods "kmod-$m-$kver-*.rpm")"; pkgs+=("$f")
done
for g in 'openrazer-*.noarch.rpm' 'v4l2loopback-[0-9]*.x86_64.rpm' 'xone-kmod-common-*.rpm' 'xpadneo-[0-9]*.rpm' 'xpadneo-akmod-modules-*.rpm'; do
    f="$(one common "$g")"; pkgs+=("$f")
done
# Only these files: everything they need is already in the image
dnf -y install --disablerepo='*' --setopt=install_weak_deps=False "${pkgs[@]}"
dnf clean all

# Microsoft's dongle firmware comes inside Universal Blue's package and we have no licence to redistribute it:
# the user downloads it themself (/usr/libexec/oculus-xbox-firmware)
rm -f /usr/lib/firmware/xow_dongle*.bin
[ -z "$(find /usr/lib/firmware -name 'xow_dongle*' -o -name 'xone_dongle*')" ] || fail "dongle firmware left in the image"
# Disabling mt76x2u for every machine would take away some MediaTek USB Wi-Fi adapters; only the Xbox dongle is
# moved off it (82-oculus-xbox-dongle.rules)
rm -f /usr/lib/modprobe.d/xone.conf
# Loaded by oculus-virtual-camera.service instead: under Secure Boot without the key, a modules-load.d entry leaves
# systemd-modules-load failed on every boot
rm /usr/lib/modules-load.d/v4l2loopback.conf

# xpadneo's rules unbind the pad from the built-in driver and hide its hidraw node even when the module cannot load
# (Secure Boot without the key). Act only once it has loaded.
rules=/usr/lib/udev/rules.d/60-xpadneo.rules
sed -i 's/^\(ACTION=="bind", .*ENV{ID_XPADNEO_SUPPORTED}="1"\)$/TEST=="\/sys\/module\/hid_xpadneo", \1/' "$rules"
# Every line that marks a pad (their number changes with the models supported)
marks="$(grep -c 'ENV{ID_XPADNEO_SUPPORTED}="1"$' "$rules")"
[ "$marks" -gt 0 ] && [ "$(grep -c '^TEST=="/sys/module/hid_xpadneo", .*ENV{ID_XPADNEO_SUPPORTED}="1"$' "$rules")" = "$marks" ] \
    || fail "$rules changed shape"
# As for v4l2loopback: not loaded at every boot, the pad loads it
rm -f /usr/lib/modules-load.d/xpadneo.conf

# Razer headsets and accessories only get lighting from OpenRazer, which OpenRGB already does: leave their devices
# alone (oculus-drivers.conf blocks the modules too)
rules=/usr/lib/udev/rules.d/99-razer.rules
for d in razerkraken razeraccessory; do
    grep -q "ENV{RAZER_DRIVER}=\"$d\"" "$rules" || fail "$rules changed shape ($d)"
    sed -i "s/^\( *\)ENV{ID_RAZER_CHROMA}=\"1\", ENV{RAZER_DRIVER}=\"$d\"\$/\1GOTO=\"razer_end\"/" "$rules"
    ! grep -q "RAZER_DRIVER}=\"$d\"" "$rules" || fail "$rules still binds $d"
done

depmod -a "$kver"
want_key="$(openssl x509 -inform der -in /nvidia/akmods-ublue.der -noout -serial | sed 's/^serial=//')"
for mod in razerkbd razermouse v4l2loopback xone_dongle xone_gip_gamepad hid_xpadneo; do
    modinfo -k "$kver" -F signer "$mod" | grep -qx 'ublue kernel' || fail "$mod is not signed by Universal Blue"
    [ "$(modinfo -k "$kver" -F sig_key "$mod" | tr -d ':' | tr a-f A-F)" = "$want_key" ] \
        || fail "$mod is not signed with /nvidia/akmods-ublue.der"
done
