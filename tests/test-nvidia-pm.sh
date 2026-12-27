#!/bin/bash
# The NVIDIA functions must get runtime power management on the "add" udev replays after the initramfs (where the
# driver already bound, without these rules), and on a later "bind". Without it the discrete GPU never powers off.
set -eu
rules="$(dirname "$0")/../rootfs/usr/lib/udev/rules.d/80-oculus-nvidia-pm.rules"
fail() { echo "FAIL: $1" >&2; exit 1; }

# sets_auto <action> <pci class>: is there a rule that turns runtime PM on for this NVIDIA function?
sets_auto() {
    local line actions
    while IFS= read -r line; do
        case "$line" in *'ATTR{vendor}=="0x10de"'*"ATTR{class}==\"$2\""*'ATTR{power/control}="auto"'*) ;; *) continue ;; esac
        actions="${line#*ACTION==\"}"; actions="${actions%%\"*}"
        case "|$actions|" in *"|$1|"*) return 0 ;; esac
    done < "$rules"
    return 1
}

for class in 0x030000 0x030200 0x040300 0x0c0330 0x0c8000; do
    for action in add bind; do
        sets_auto "$action" "$class" || fail "no runtime PM for class $class on $action"
    done
done
if sets_auto remove 0x030000; then fail "matched a removal"; fi
echo "test-nvidia-pm: ok"
