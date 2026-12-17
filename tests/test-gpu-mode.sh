#!/bin/bash
# oculus-gpu-mode status must find which GPU the monitors are wired to, on a laptop and on a desktop, and must
# refuse integrated-only / Hybrid when every monitor is on the NVIDIA card.
set -eu
script="$(dirname "$0")/../rootfs/usr/libexec/oculus-gpu-mode"
work="$(mktemp -d)"
trap 'find "$work" -delete' EXIT

# fixture <name> <connector card> <connector name> <status> [<connector card> <connector name> <status>]...
# card0 is Intel, card1 is NVIDIA
fixture() {
    local d="$work/$1"; shift
    mkdir -p "$d/pci_i" "$d/pci_n" "$d/card0" "$d/card1"
    echo 0x8086 > "$d/pci_i/vendor"; echo 0x10de > "$d/pci_n/vendor"
    ln -s ../pci_i "$d/card0/device"; ln -s ../pci_n "$d/card1/device"
    while [ $# -ge 3 ]; do
        mkdir "$d/$1-$2"; ln -s "../$1" "$d/$1-$2/device"; echo "$3" > "$d/$1-$2/status"
        shift 3
    done
    echo "$d"
}

status() { OCULUS_DRM_DIR="$1" OCULUS_GPU_STATUS="$work/out.json" bash "$script" status; jq -r "$2" "$work/out.json"; }

desktop="$(fixture desktop card0 DP-1 disconnected card1 DP-4 connected)"
[ "$(status "$desktop" .panel_gpu)" = nvidia ]
[ "$(status "$desktop" .display_on_integrated)" = false ]
[ "$(status "$desktop" .display_on_nvidia)" = true ]
[ "$(status "$desktop" .gpu_choice)" = false ]

laptop="$(fixture laptop card0 eDP-1 connected card1 DP-4 disconnected)"
[ "$(status "$laptop" .panel_gpu)" = intel ]
[ "$(status "$laptop" .display_on_integrated)" = true ]

both="$(fixture both card0 HDMI-A-1 connected card1 DP-4 connected)"
[ "$(status "$both" .display_on_integrated)" = true ]
[ "$(status "$both" .display_on_nvidia)" = true ]

none="$(fixture none card0 DP-1 disconnected card1 DP-4 disconnected)"
[ "$(status "$none" .panel_gpu)" = unknown ]
[ "$(status "$none" .display_on_integrated)" = true ]

echo "ok: gpu mode display wiring"
