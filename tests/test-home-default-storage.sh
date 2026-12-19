#!/usr/bin/bash
# New homes are subvolumes only on an encrypted Btrfs volume.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/rootfs/usr/libexec/oculus-home-default-storage"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/findmnt" <<'SH'
#!/usr/bin/bash
case "$*" in *FSTYPE*) echo "$TEST_FSTYPE" ;; *) echo /dev/mapper/root ;; esac
SH
cat > "$work/bin/lsblk" <<'SH'
#!/usr/bin/bash
printf '%s\n' $TEST_KINDS
SH
chmod +x "$work/bin/"*

check() {
    TEST_FSTYPE=$1 TEST_KINDS=$2 PATH="$work/bin:$PATH" OCULUS_HOMED_CONF="$work/conf" bash "$script"
    local got=no
    [ -f "$work/conf" ] && grep -qx DefaultStorage=subvolume "$work/conf" && got=yes
    [ "$got" = "$3" ] || { echo "FAIL: $1 '$2' gave $got, wanted $3" >&2; exit 1; }
}
check btrfs "crypt part disk" yes
check btrfs "part disk" no
check ext4 "crypt part disk" no
echo "home-default-storage: ok"
