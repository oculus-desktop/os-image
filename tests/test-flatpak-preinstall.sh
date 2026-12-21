#!/bin/bash
# Test for rootfs/usr/libexec/oculus-flatpak-preinstall against real libflatpak: a throwaway repository with a tiny
# runtime and two apps, installed into a scratch installation. Nothing is downloaded and the system is not touched.
# Needs flatpak, python3-gi and the Flatpak typelib.
# Checks: installs what is missing, runtime included; reports progress; a removed app is not reinstalled; an app that
# cannot be installed makes it exit non-zero and is retried.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-flatpak-preinstall"
work=$(mktemp -d /var/tmp/preinstall-test.XXXXXX); trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
arch=$(flatpak --default-arch)
export FLATPAK_USER_DIR="$work/inst" XDG_CACHE_HOME="$work/cache"

build() {    # build <directory> <metadata> [--runtime]
    local dir=$1 files=files
    mkdir -p "$dir/files/bin" "$dir/export"; printf '%b' "$2" > "$dir/metadata"
    [ "${3:-}" = --runtime ] && { mkdir "$dir/usr"; mv "$dir/files/bin" "$dir/usr/"; files=usr; }
    head -c 200000 /dev/urandom > "$dir/$files/bin/data"
    flatpak build-export ${3:-} --disable-sandbox --no-update-summary "$work/repo" "$dir" stable >/dev/null
}
app() { build "$work/$1" "[Application]\nname=$1\nruntime=com.example.Platform/$arch/stable\n"; flatpak build-update-repo "$work/repo" >/dev/null; }
build "$work/rt" "[Runtime]\nname=com.example.Platform\n" --runtime
app com.example.One; app com.example.Two
flatpak remote-add --user --no-gpg-verify oculus "$work/repo"

export OCULUS_PREINSTALL_INSTALLATION="$work/inst" OCULUS_PREINSTALL_LIST="$work/list" \
    OCULUS_PREINSTALL_STATE="$work/state" OCULUS_PREINSTALL_STATUS="$work/run/status.json" \
    OCULUS_REPLACED_LIST="$here/../rootfs/usr/share/oculus/replaced.list" OCULUS_APP_SYNC_STATUS="$work/sync.json"
# not `flatpak info`: it aborts on these bare test apps (flatpak 1.18)
installed() { flatpak list --user --all --columns=application | grep -qx "$1"; }
status() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["state"], d["fraction"])' "$OCULUS_PREINSTALL_STATUS"; }

printf '# comment\n\ncom.example.One\ncom.example.Two extra\n' > "$OCULUS_PREINSTALL_LIST"
# run through a wrapper that records every status written
python3 -I -B - "$script" > "$work/states" <<'PY' || fail "first run should succeed"
import sys, importlib.util, importlib.machinery
loader = importlib.machinery.SourceFileLoader("preinstall", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("preinstall", loader))
loader.exec_module(module)
real = module.write_status
def record(state, fraction=0.0):
    print(state, fraction)
    real(state, fraction)
module.write_status = record
sys.exit(module.main())
PY
python3 -I - "$work/states" <<'PY' || fail "progress: $(tr '\n' ',' < "$work/states")"
import sys
rows = [line.split() for line in open(sys.argv[1])]
installing = [float(f) for s, f in rows if s == "installing"]
assert rows[0][0] == "waiting" and rows[-1][0] == "done", rows
assert installing == sorted(installing) and installing[0] == 0 and 0 < installing[-1] <= 1, installing
assert len(set(installing)) > 2, installing
PY
installed com.example.One && installed com.example.Two || fail "both apps installed"
installed com.example.Platform || fail "the runtime comes with them"
[ "$(status)" = "done 1.0" ] || fail "status after success: $(status)"

flatpak uninstall --user --noninteractive -y com.example.One >/dev/null
"$script" || fail "second run should succeed"
! installed com.example.One || fail "an app the user removed must not come back"

printf 'com.example.Three\n' >> "$OCULUS_PREINSTALL_LIST"
if "$script" 2>/dev/null; then fail "a missing app must exit non-zero"; fi
[ "$(status)" = "failed 0.0" ] || fail "status after failure: $(status)"
app com.example.Three
"$script" || fail "retry should succeed"
installed com.example.Three || fail "the failed app is retried"

# a replaced default app goes once its successor is there, and only if it came from us
old=org.gnome.FileRoller new=com.oculusdesktop.archives
app "$old"
printf '%s\n' "$old" > "$OCULUS_PREINSTALL_LIST"
"$script" || fail "installing the old default"
printf '%s\n' "$new" > "$OCULUS_PREINSTALL_LIST"
if "$script" 2>/dev/null; then fail "the successor is not published yet"; fi
installed "$old" || fail "the old app stays while its successor is missing"
app "$new"
"$script" || fail "installing the successor"
installed "$new" || fail "the successor is installed"
! installed "$old" || fail "the old app is removed"
[ ! -e "$OCULUS_PREINSTALL_STATE/$old" ] || fail "the removal happens once"
flatpak install --user --noninteractive -y oculus "$old" >/dev/null
"$script" || fail "run after the user put it back"
installed "$old" || fail "an app the user installed again must stay"
flatpak uninstall --user --noninteractive -y "$old" >/dev/null

# from another remote: the user's own, even with our marker
flatpak remote-add --user --no-gpg-verify elsewhere "$work/repo"
flatpak install --user --noninteractive -y elsewhere "$old" >/dev/null
touch "$OCULUS_PREINSTALL_STATE/$old"
"$script" || fail "run with a copy from elsewhere"
installed "$old" || fail "a copy from another remote must stay"

# offline: the remote cannot be read
printf 'com.example.Four\n' >> "$OCULUS_PREINSTALL_LIST"; mv "$work/repo" "$work/away"
if "$script" 2>/dev/null; then fail "an unreachable remote must exit non-zero"; fi
[ "$(status)" = "failed 0.0" ] || fail "status when offline: $(status)"
# while oculus-app-sync works, this waits its turn
mv "$work/away" "$work/repo"
echo '{"state": "working"}' > "$OCULUS_APP_SYNC_STATUS"
if "$script" 2>/dev/null; then fail "must wait for oculus-app-sync"; fi
echo "ok"
