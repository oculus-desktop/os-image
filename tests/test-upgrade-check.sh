#!/bin/bash
# Mock-based test for rootfs/usr/libexec/oculus-upgrade-check: allowed, blocked, and everything that can't be told.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-upgrade-check"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/apps"

cat > "$work/bin/bootc" <<'EOS'
#!/bin/bash
echo '{"spec":{"image":{"image":"localhost:5000/os/image:latest","transport":"registry"}},"status":{"booted":{"image":{"imageDigest":"sha256:old"}}}}'
EOS
cat > "$work/bin/skopeo" <<'EOS'
#!/bin/bash
echo "$*" >>"$MOCK_LOG"
[ -z "${MOCK_OFFLINE:-}" ] || exit 1
case " $* " in
    *" --config "*) echo "{\"config\":{\"Labels\":{${MOCK_LABEL}}}}" ;;
    *) echo "${MOCK_DIGEST:-sha256:new}" ;;
esac
EOS
cat > "$work/bin/oculus-app-access" <<'EOS'
#!/bin/bash
grep -q '^version 27.0$' || exit 2
[ -z "${MOCK_BLOCKED:-}" ] && exit 0
printf 'com.example.App\tlibgone.so.1\n'
exit 1
EOS
chmod +x "$work"/bin/*

export PATH="$work/bin:$PATH" OCULUS_APPS_DIR="$work/apps" OCULUS_RUN_DIR="$work/run" MOCK_LOG="$work/log"
export MOCK_LABEL="\"org.oculus.provides\":\"$(echo 'version 27.0' | gzip -9n | base64 -w0)\""
: > "$MOCK_LOG"
fail() { echo "FAIL: $*" >&2; exit 1; }

"$script" || fail "held back with no apps installed"
[ ! -s "$MOCK_LOG" ] || fail "asked the server with no apps installed"

mkdir -p "$work/apps/com.example.App/current"
"$script" || fail "held back apps that would still run"
grep -qF -- '--config docker://localhost:5000/os/image@sha256:new' "$MOCK_LOG" || fail "wrong reference"

if out=$(MOCK_BLOCKED=1 "$script"); then fail "allowed an upgrade that breaks an app"; fi
grep -q 'com.example.App (needs libgone.so.1)' <<<"$out" || fail "does not name the app: $out"
[ "$(cut -f1 "$work/run/upgrade-blocked")" = com.example.App ] || fail "no list of apps"
[ "$(stat -c %a "$work/run/upgrade-blocked")" = 644 ] || fail "list not world-readable"

MOCK_DIGEST=sha256:old MOCK_BLOCKED=1 "$script" || fail "held back with nothing to upgrade to"
[ ! -e "$work/run/upgrade-blocked" ] || fail "list outlived the reason"

if MOCK_OFFLINE=1 "$script" >/dev/null; then fail "allowed without an answer"; fi
if MOCK_LABEL='' "$script" >/dev/null; then fail "allowed an image that says nothing"; fi
if MOCK_LABEL='"org.oculus.provides":"nonsense"' "$script" >/dev/null 2>&1; then fail "allowed a broken list"; fi

echo ok
