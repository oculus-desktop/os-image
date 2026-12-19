#!/usr/bin/bash
# oculus-home-grow resizes only a homed LUKS btrfs home, and never fails.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/rootfs/usr/libexec/oculus-home-grow"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/home"

cat > "$tmp/bin/getent" <<STUB
#!/usr/bin/bash
[ "\$2" = 60001 ] && echo "ada:x:60001:60001::$tmp/home:/bin/bash"
STUB
printf '#!/usr/bin/bash\necho "$MOUNT"\n' > "$tmp/bin/findmnt"
printf '#!/usr/bin/bash\necho "$*" >> "%s/calls"; exit "${BTRFS_STATUS:-0}"\n' "$tmp" > "$tmp/bin/btrfs"
chmod +x "$tmp/bin/"*

run() { : > "$tmp/calls"; MOUNT="$1" PATH="$tmp/bin:$PATH" "$script" "${2:-60001}" 2>/dev/null; }

run '/dev/mapper/home-ada[/ada] btrfs'
grep -qx "filesystem resize max $(realpath "$tmp/home")" "$tmp/calls"
BTRFS_STATUS=1 run '/dev/mapper/home-ada[/ada] btrfs'
for mount in '/dev/mapper/oculus-root[/var] btrfs' '/dev/mapper/home-ada ext4' '/dev/mapper/home-bob btrfs' ''; do
    run "$mount"
    test ! -s "$tmp/calls"
done
run '/dev/mapper/home-ada btrfs' 1000
test ! -s "$tmp/calls"
echo "home-grow: ok"
