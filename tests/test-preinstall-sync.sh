#!/bin/bash
# The default apps in rootfs/usr/share/oculus/preinstall.list must match the `default: true` entries of
# flatpak-remote/apps/apps.yml (the remote only builds apps listed there; a drift means a default app that
# either does not exist on the remote or is built but never preinstalled).
# Usage: test-preinstall-sync.sh [path-or-URL of apps.yml]   (default: flatpak-remote main on GitHub)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src=${1:-https://raw.githubusercontent.com/oculus-desktop/flatpak-remote/main/apps/apps.yml}
yml=$(mktemp); trap 'rm -f "$yml"' EXIT
case "$src" in
  http*) curl -fsSL --retry 3 "$src" -o "$yml" ;;
  *) cp "$src" "$yml" ;;
esac
# flow-style entries: `  - {id: app.id, ..., default: true, ...}`; the entry may continue on the next line
want=$(grep -E '^\s*-\s*\{id:' "$yml" | grep -E 'default:\s*true' | sed -E 's/^\s*-\s*\{id:\s*([^,} ]+).*/\1/' | sort)
have=$(grep -vE '^\s*(#|$)' "$here/../rootfs/usr/share/oculus/preinstall.list" | awk '{print $1}' | sort)
[ -n "$want" ] || { echo "FAIL: found no default: true apps in $src" >&2; exit 1; }
if [ "$want" != "$have" ]; then
  echo "FAIL: preinstall.list and apps.yml (default: true) differ:" >&2
  diff <(echo "$have") <(echo "$want") | sed 's/^</  only in preinstall.list:/; s/^>/  only in apps.yml:        /' | grep -E '^ ' >&2 || true
  exit 1
fi
# an app that replaces another has to be one of the defaults, or the old one is never removed
while read -r old new; do
  grep -qx "$new" <<<"$have" || { echo "FAIL: replaced.list: $new (replacing $old) is not a default app" >&2; exit 1; }
done < <(grep -vE '^\s*(#|$)' "$here/../rootfs/usr/share/oculus/replaced.list")
echo "ok: $(echo "$have" | wc -l) default apps in sync"
