#!/bin/bash
# oculus-nvidia-mok check with a fake firmware and fake hardware.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat > "$tmp/bin/mokutil" <<'M'
#!/bin/sh
case "$1" in
--sb-state) echo "SecureBoot $SB" ;;
--test-key) [ -e "$OCULUS_ROOT/enrolled" ] && echo "x is already enrolled" || echo "x is not enrolled" ;;
--list-new) [ -e "$OCULUS_ROOT/queued" ] && echo "CN=ublue kernel" || true ;;
--import) cat >/dev/null; : > "$OCULUS_ROOT/queued" ;;
esac
M
printf '#!/bin/sh\ncase "$2" in *p0000024E) echo razerkbd ;; *) echo razerkraken ;; esac\n' > "$tmp/bin/modprobe"
chmod +x "$tmp/bin/"*
fail() { echo "FAIL: $1" >&2; exit 1; }

# fresh [done]: an empty machine
fresh() {
    r="$tmp/r"; rm -rf "$r"
    mkdir -p "$r/sys/firmware/efi" "$r/usr/share/oculus/secureboot" "$r/var/lib/oculus"
    : > "$r/usr/share/oculus/secureboot/akmods-ublue.der"
    [ "${1:-}" != done ] || : > "$r/var/lib/oculus/initial-setup.done"
}
razer() { mkdir -p "$r/sys/bus/hid/devices/0003:1532:$1.0001"; echo "hid:v00001532p0000$1" > "$r/sys/bus/hid/devices/0003:1532:$1.0001/modalias"; }
dongle() { mkdir -p "$r/sys/bus/usb/devices/1-2"; echo 045e > "$r/sys/bus/usb/devices/1-2/idVendor"; echo 02fe > "$r/sys/bus/usb/devices/1-2/idProduct"; }
# expect <what> <status> <key> <reasons>
expect() {
    PATH="$tmp/bin:$PATH" SB="${SB:-enabled}" OCULUS_ROOT="$r" "$root/rootfs/usr/libexec/oculus-nvidia-mok" check
    got="$(jq -r '"\(.status) \(.key) \(.reasons | join(","))"' "$r/run/oculus/mok-status.json")"
    [ "$got" = "$2 $3 $4" ] || fail "$1: got '$got'"
}

fresh done; expect "no hardware" not-needed missing ""
fresh done; razer 0560; expect "Razer headset only" not-needed missing ""
fresh done; razer 024E; expect "Razer keyboard" needs-enrollment missing razer
fresh done; dongle; expect "Xbox adapter" needs-enrollment missing xbox-dongle
: > "$r/enrolled"; expect "enrolled" enrolled enrolled xbox-dongle
fresh done; : > "$r/queued"; expect "approved for the camera" pending-reboot queued ""
fresh; razer 024E; expect "first boot queues the key" pending-reboot queued razer
fresh; expect "first boot, nothing to approve" not-needed missing ""
fresh done; dongle; SB=disabled expect "Secure Boot off" not-needed not-required xbox-dongle
echo "test-mok-status: ok"
