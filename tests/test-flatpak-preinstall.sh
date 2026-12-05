#!/bin/bash
# Mock-based test for rootfs/usr/libexec/oculus-flatpak-preinstall.
# Shims `flatpak` on PATH and checks: installs once, skips installed apps, a removed app is not reinstalled,
# and a failed install makes the script exit non-zero and is retried.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-flatpak-preinstall"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/flatpak" <<'EOF'
#!/bin/bash
case "$1" in
  info) grep -qx "${@: -1}" "$MOCK_INSTALLED" ;;
  install)
    id="${@: -1}"
    echo "$id" >> "$MOCK_CALLS"
    [ "$id" = "$MOCK_FAIL" ] && exit 1
    echo "$id" >> "$MOCK_INSTALLED" ;;
esac
EOF
chmod +x "$work/bin/flatpak"
# dbus-run-session -- <cmd>: the real one starts a private session bus; the test just runs the command
printf '#!/bin/bash\nshift\nexec "$@"\n' > "$work/bin/dbus-run-session"
chmod +x "$work/bin/dbus-run-session"
export PATH="$work/bin:$PATH" MOCK_INSTALLED="$work/installed" MOCK_CALLS="$work/calls" MOCK_FAIL=""
export OCULUS_PREINSTALL_LIST="$work/list" OCULUS_PREINSTALL_STATE="$work/state"
printf '# comment\n\napp.one\napp.two extra\napp.three\n' > "$OCULUS_PREINSTALL_LIST"
: > "$work/calls"; echo app.three > "$MOCK_INSTALLED"
fail() { echo "FAIL: $*" >&2; exit 1; }

"$script" 2>/dev/null || fail "first run should succeed"
[ "$(sort "$work/calls" | tr '\n' ' ')" = "app.one app.two " ] || fail "installs only the missing apps: $(cat "$work/calls")"

: > "$work/calls"; grep -vx app.one "$MOCK_INSTALLED" > "$work/tmp"; mv "$work/tmp" "$MOCK_INSTALLED"
"$script" 2>/dev/null || fail "second run should succeed"
[ ! -s "$work/calls" ] || fail "an app the user removed must not come back: $(cat "$work/calls")"

printf 'app.four\n' >> "$OCULUS_PREINSTALL_LIST"; export MOCK_FAIL=app.four
if "$script" 2>/dev/null; then fail "a failed install must exit non-zero"; fi
: > "$work/calls"; export MOCK_FAIL=""
"$script" 2>/dev/null || fail "retry should succeed"
[ "$(cat "$work/calls")" = "app.four" ] || fail "the failed app is retried: $(cat "$work/calls")"
echo "ok"

# --- oculus-flatpak-seed ---
seedscript="$here/../rootfs/usr/libexec/oculus-flatpak-seed"
export OCULUS_FLATPAK_SEED="$work/seed" OCULUS_FLATPAK_DEST="$work/dest" OCULUS_PREINSTALL_STATE="$work/sstate"
mkdir -p "$work/seed/repo" "$work/seed/app/app.one"; echo cfg > "$work/seed/repo/config"
"$seedscript" || fail "seeding should succeed"
[ -f "$work/dest/repo/config" ] && [ -d "$work/dest/app/app.one" ] || fail "seed content copied into the system installation"
[ -e "$work/sstate/.seeded" ] || fail "seed marker written"
ls -A "$work/dest" | grep -q '^\.seed\.' && fail "temp dir left behind"
rm -rf "$work/dest/app"; "$seedscript"
[ ! -e "$work/dest/app" ] || fail "an already-seeded system must not be re-seeded (removed apps stay removed)"
# an existing installation (earlier network installs) is left alone
rm -rf "$work/dest" "$work/sstate"; mkdir -p "$work/dest/repo"; echo mine > "$work/dest/repo/config"
"$seedscript"; [ "$(cat "$work/dest/repo/config")" = mine ] || fail "existing installation overwritten"
[ ! -d "$work/dest/app" ] || fail "existing installation was merged into"
# no seed in the image: no-op
rm -rf "$work/seed"; "$seedscript" || fail "missing seed is a no-op"
echo "seed ok"
