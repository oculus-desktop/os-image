#!/bin/bash
# Test for rootfs/usr/libexec/oculus-app-sync against real libflatpak and a throwaway repository, in a scratch
# installation: nothing is downloaded and the system is not touched. Needs flatpak, python3-gi and the Flatpak typelib.
# Checks: downloads ahead without installing; installs, updates and removes replaced apps at the start of a new image,
# from the downloads with the repository gone; does nothing on the same image or a first boot; progress only rises; the
# gate drives the splash and lets go.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-app-sync"
work=$(mktemp -d /var/tmp/app-sync-test.XXXXXX); trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
arch=$(flatpak --default-arch)
export FLATPAK_USER_DIR="$work/inst" XDG_CACHE_HOME="$work/cache"

build() {    # build <directory> <metadata> [--runtime]
    local dir=$1 files=files
    mkdir -p "$dir/files/bin" "$dir/export"; printf '%b' "$2" > "$dir/metadata"
    [ "${3:-}" = --runtime ] && { mkdir -p "$dir/usr"; rm -rf "$dir/usr/bin"; mv "$dir/files/bin" "$dir/usr/"; files=usr; }
    head -c 200000 /dev/urandom > "$dir/$files/bin/data"
    flatpak build-export ${3:-} --disable-sandbox --no-update-summary "$work/repo" "$dir" stable >/dev/null
}
app() { build "$work/$1" "[Application]\nname=$1\nruntime=com.example.Platform/$arch/stable\n"; flatpak build-update-repo "$work/repo" >/dev/null; }
build "$work/rt" "[Runtime]\nname=com.example.Platform\n" --runtime
app com.example.One; app org.gnome.FileRoller
flatpak remote-add --user --no-gpg-verify oculus "$work/repo"

image="$work/deploy/default/deploy/abc.0/usr/share/oculus"; mkdir -p "$image" "$work/state"
export OCULUS_PREINSTALL_INSTALLATION="$work/inst" OCULUS_PREINSTALL_LIST="$work/list" \
    OCULUS_PREINSTALL_STATE="$work/state" OCULUS_PREINSTALL_STATUS="$work/run/preinstall.json" \
    OCULUS_REPLACED_LIST="$here/../rootfs/usr/share/oculus/replaced.list" \
    OCULUS_APP_SYNC_DIR="$work/sync" OCULUS_APP_SYNC_STATUS="$work/run/status.json" \
    OCULUS_APP_SYNC_DEPLOY="$work/deploy" OCULUS_APP_SYNC_DEPLOYMENTS="cat $work/deployments.json" \
    OCULUS_APP_SYNC_ONLINE=true
deployments() {    # deployments <booted digest> <staged digest>
    printf '{"deployments": [{"staged": true, "booted": false, "osname": "default", "checksum": "abc", "serial": 0, "container-image-reference-digest": "%s"}, {"booted": true, "staged": false, "container-image-reference-digest": "%s"}]}' "$2" "$1" > "$work/deployments.json"
}
installed() { flatpak list --user --all --columns=application | grep -qx "$1"; }
commit() { flatpak list --user --all --columns=application,active | awk -v a="$1" '$1 == a { print $2 }'; }
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$OCULUS_APP_SYNC_STATUS" "$1"; }

# first boot: nothing installed yet, so only the digest is noted
printf 'com.example.One\norg.gnome.FileRoller\n' > "$OCULUS_PREINSTALL_LIST"
deployments sha256:one sha256:one
"$script" apply || fail "first boot"
! installed com.example.One || fail "first boot installs nothing"
rootfs_preinstall="$here/../rootfs/usr/libexec/oculus-flatpak-preinstall"
"$rootfs_preinstall" || fail "setting up the old system"

# an update is staged that replaces File Roller, adds Two and has a newer One
app com.example.One; app com.example.Two; app com.oculusdesktop.archives
printf 'com.example.One\ncom.example.Two\ncom.oculusdesktop.archives\n' > "$image/preinstall.list"
deployments sha256:one sha256:two
before=$(commit com.example.One)
"$script" prefetch || fail "prefetch"
! installed com.example.Two || fail "prefetch installs nothing"
[ "$(commit com.example.One)" = "$before" ] || fail "prefetch updates nothing"
grep -q com.example.Two "$work/sync/pending.json" || fail "the plan is kept"

# the new image starts, with the repository unreachable
cp "$image/preinstall.list" "$OCULUS_PREINSTALL_LIST"
mv "$work/repo" "$work/away"
deployments sha256:two sha256:two
# the network is "up" but the remote is not there: the downloads are enough, replaced apps included
"$script" apply || fail "apply from the downloads"
installed com.example.Two && installed com.oculusdesktop.archives || fail "new apps installed offline"
[ "$(commit com.example.One)" != "$before" ] || fail "updated offline"
! installed org.gnome.FileRoller || fail "the replaced app is removed"
[ "$(field state)" = done ] || fail "status"
[ ! -e "$work/sync/pending.json" ] || fail "the plan is used up"
mv "$work/away" "$work/repo"

# the same image again: nothing to do
rm "$OCULUS_APP_SYNC_STATUS"
"$script" apply || fail "same image"
[ ! -e "$OCULUS_APP_SYNC_STATUS" ] || fail "nothing is said on the same image"

# offline with nothing downloaded: gives up at once and tries again next time
app com.example.Three; printf 'com.example.Three\n' >> "$OCULUS_PREINSTALL_LIST"
deployments sha256:three sha256:three
if OCULUS_APP_SYNC_ONLINE=false "$script" apply 2>/dev/null; then fail "offline is not finished"; fi
[ "$(field state)" = done ] || fail "status when offline"
! grep -q three "$work/sync/digest.json" || fail "the image is not marked done"

# online with nothing downloaded: all of it over the network, progress only rising
python3 -I -B - "$script" > "$work/progress" <<'PY' || fail "apply over the network"
import sys, importlib.util, importlib.machinery
loader = importlib.machinery.SourceFileLoader("sync", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("sync", loader))
loader.exec_module(module)
real = module.Progress.write
def record(self, state="working"):
    print(self.fraction, self.message)
    real(self, state)
module.Progress.write = record
sys.exit(module.main(["apply"]))
PY
installed com.example.Three || fail "installed over the network"
python3 -I - "$work/progress" <<'PY' || fail "progress: $(tr '\n' ',' < "$work/progress")"
import sys
rows = [line.split(" ", 1) for line in open(sys.argv[1])]
fractions = [float(f) for f, _ in rows]
assert fractions == sorted(fractions) and fractions[-1] == 1.0, fractions
assert any("Downloading Three (1 of" in line for _, line in rows), rows
PY

# a replaced app stays, and isn't said to be removed, while its successor can't be had
flatpak uninstall --user -y --noninteractive com.oculusdesktop.archives >/dev/null
flatpak install --user -y --noninteractive oculus org.gnome.FileRoller >/dev/null
ostree refs --repo="$work/repo" --delete "app/com.oculusdesktop.archives/$arch/stable"
flatpak build-update-repo "$work/repo" >/dev/null
printf 'com.oculusdesktop.archives\n' > "$OCULUS_PREINSTALL_LIST"; touch "$work/state/org.gnome.FileRoller"
deployments sha256:four sha256:four
"$script" apply 2>/dev/null || fail "apply with an unpublished successor"
installed org.gnome.FileRoller || fail "the old app is kept"
! grep -q Removing "$OCULUS_APP_SYNC_STATUS" || fail "nothing is said to be removed: $(cat "$OCULUS_APP_SYNC_STATUS")"

# bytes arriving move the bar only when Flatpak has gone quiet, so the bar doesn't race past what it reports
python3 -I -B - "$script" <<'PY' || fail "the byte count and Flatpak's reports"
import sys, time, itertools, importlib.util, importlib.machinery
loader = importlib.machinery.SourceFileLoader("sync", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("sync", loader))
loader.exec_module(module)
count = itertools.count(0, 10_000_000)
module.received = lambda: next(count)
progress = module.Progress()
progress.share, progress.heard = (0.0, 1.0, 100_000_000, 0), time.monotonic()
time.sleep(5)
assert progress.fraction == 0.0, progress.fraction
progress.heard -= 60
time.sleep(5)
assert progress.fraction > 0.0, progress.fraction
progress.done()
PY

# the gate: shows what the worker says, and leaves when it is done
cat > "$work/plymouth" <<PL
#!/bin/sh
echo "\$*" >> $work/splash
case \$1 in watch-keystroke) sleep 30 ;; esac
PL
chmod +x "$work/plymouth"
export OCULUS_APP_SYNC_PLYMOUTH="$work/plymouth"
say() { python3 -I -c 'import json,sys,time; json.dump({"state": sys.argv[2], "fraction": 0.42, "message": "Installing Fonts (1 of 2)", "activity": time.monotonic()}, open(sys.argv[1], "w"))' "$OCULUS_APP_SYNC_STATUS" "$1"; }
say done; : > "$work/splash"
timeout 20 "$script" gate || fail "gate when done"
[ ! -s "$work/splash" ] || fail "nothing on the splash when there is nothing to do"
say working
( sleep 2; say done ) &
timeout 20 "$script" gate || fail "gate while working"
wait
grep -q 'change-mode --updates' "$work/splash" && grep -q 'system-update --progress=42' "$work/splash" \
    && grep -q 'display-message --text=Installing Fonts (1 of 2) · 42%' "$work/splash" && tail -1 "$work/splash" | grep -q 'boot-up' \
    || fail "splash: $(tr '\n' ',' < "$work/splash")"
# stalled, then the hard limit
say working; : > "$work/splash"
OCULUS_APP_SYNC_STALL=1 OCULUS_APP_SYNC_LIMIT=4 timeout 20 "$script" gate || fail "gate at the limit"
grep -q 'Press C' "$work/splash" || fail "no offer to continue: $(tr '\n' ',' < "$work/splash")"
echo "ok"
