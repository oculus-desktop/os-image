#!/usr/bin/bash
# Identity files of an ID mapped home go back to nobody; other homes and symlinks are left alone.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/rootfs/usr/libexec/oculus-home-identity"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
# Ownership cannot be changed without root: a path named in $OWNED_WRONG is not nobody's until chown is asked
cat > "$work/bin/stat" <<'SH'
#!/usr/bin/bash
case "${!#}" in */plain.homedir) echo 1000 ;; *) echo 65534 ;; esac
SH
cat > "$work/bin/find" <<'SH'
#!/usr/bin/bash
grep -qxF "$1" "$OWNED_WRONG" && echo "$1" || true
SH
cat > "$work/bin/chown" <<'SH'
#!/usr/bin/bash
echo "$*" >> "$CHOWNED"
SH
chmod +x "$work/bin/"*

homes=$work/homes
for user in wrong right plain; do
    mkdir -p "$homes/$user.homedir/.identity-blob"
    touch "$homes/$user.homedir/.identity"
done
mkdir -p "$homes/linked.homedir"
ln -s /etc/shadow "$homes/linked.homedir/.identity"
export OWNED_WRONG=$work/wrong CHOWNED=$work/chowned
printf '%s\n' "$homes/wrong.homedir/.identity" "$homes/wrong.homedir/.identity-blob" \
    "$homes/plain.homedir/.identity" "$homes/linked.homedir/.identity" > "$OWNED_WRONG"
touch "$CHOWNED"

PATH="$work/bin:$PATH" OCULUS_HOMES=$homes bash "$script" > /dev/null

want="-R -P -h 65534:65534 $homes/wrong.homedir/.identity
-R -P -h 65534:65534 $homes/wrong.homedir/.identity-blob"
[ "$(cat "$CHOWNED")" = "$want" ] || { echo "FAIL: chown was asked for:" >&2; cat "$CHOWNED" >&2; exit 1; }
echo "home-identity: ok"
