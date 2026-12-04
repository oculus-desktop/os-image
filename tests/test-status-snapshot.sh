#!/bin/bash
# Mock-based test for oculus-bootc-status-snapshot: status always, check only when unmetered and stale.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-bootc-status-snapshot"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/bootc" <<'EOS'
#!/bin/bash
case "$1" in
    status) echo '{"status":{"staged":null}}' ;;
    upgrade) echo "No changes in: docker://example/os-image:latest"; echo x >> "$MOCK_CHECK_LOG" ;;
esac
EOS
printf '#!/bin/bash\nexit 0\n' > "$work/unmetered-ok"
printf '#!/bin/bash\nexit 1\n' > "$work/unmetered-no"
chmod +x "$work"/bin/* "$work"/unmetered-*

export PATH="$work/bin:$PATH" OCULUS_RUN_DIR="$work/run" MOCK_CHECK_LOG="$work/checks"
: > "$MOCK_CHECK_LOG"
fail() { echo "FAIL: $*" >&2; exit 1; }

OCULUS_UNMETERED_CHECK="$work/unmetered-no" "$script"
grep -q staged "$work/run/bootc-status.json" || fail "no status snapshot"
[ ! -e "$work/run/bootc-check.txt" ] || fail "checked on a metered network"

OCULUS_UNMETERED_CHECK="$work/unmetered-ok" "$script"
grep -q "No changes" "$work/run/bootc-check.txt" || fail "no check snapshot"
[ "$(stat -c %a "$work/run/bootc-status.json")" = 644 ] || fail "status not world-readable"

OCULUS_UNMETERED_CHECK="$work/unmetered-ok" "$script"
[ "$(wc -l < "$MOCK_CHECK_LOG")" = 1 ] || fail "re-checked within 30 minutes"

OCULUS_UNMETERED_CHECK="$work/unmetered-ok" "$script" --force-check
[ "$(wc -l < "$MOCK_CHECK_LOG")" = 2 ] || fail "--force-check did not re-check"

echo ok
