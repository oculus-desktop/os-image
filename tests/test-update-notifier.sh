#!/bin/bash
# Mock-based test for rootfs/usr/libexec/oculus-update-notifier.
# Shims `bootc` and `notify-send` on PATH and checks the three states plus notify-once-per-digest.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-update-notifier"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/bootc" <<'EOF'
#!/bin/bash
cat "$MOCK_BOOTC_JSON"
EOF
cat > "$work/bin/notify-send" <<'EOF'
#!/bin/bash
echo "called" >> "$MOCK_NOTIFY_LOG"
echo "${MOCK_ACTION:-}"
EOF
cat > "$work/bin/gdbus" <<'EOF'
#!/bin/bash
echo "reboot" >> "$MOCK_NOTIFY_LOG"
EOF
chmod +x "$work"/bin/*

export OCULUS_BOOTC_STATUS="$work/status.json" OCULUS_UPGRADE_BLOCKED="$work/blocked"
export PATH="$work/bin:$PATH" XDG_STATE_HOME="$work/state" MOCK_NOTIFY_LOG="$work/log" MOCK_BOOTC_JSON="$work/status.json"
: > "$work/log"
fail() { echo "FAIL: $*" >&2; exit 1; }
calls() { wc -l < "$work/log"; }

# 1. Up to date: staged null -> no notification
echo '{"status":{"staged":null,"booted":{"image":{"imageDigest":"sha256:aaa"}},"rollback":null}}' > "$MOCK_BOOTC_JSON"
"$script"; [ "$(calls)" = 0 ] || fail "notified when up to date"

# 2. Staged -> exactly one notification
echo '{"status":{"staged":{"image":{"imageDigest":"sha256:bbb"}},"booted":{"image":{"imageDigest":"sha256:aaa"}},"rollback":null}}' > "$MOCK_BOOTC_JSON"
"$script"; [ "$(calls)" = 1 ] || fail "expected 1 notification, got $(calls)"

# 3. Same digest again -> not repeated
"$script"; [ "$(calls)" = 1 ] || fail "repeated notification for same digest"

# 4. New staged digest -> notified again
echo '{"status":{"staged":{"image":{"imageDigest":"sha256:ccc"}},"booted":{"image":{"imageDigest":"sha256:aaa"}},"rollback":null}}' > "$MOCK_BOOTC_JSON"
"$script"; [ "$(calls)" = 2 ] || fail "new digest was not notified"

# 5. "Restart Now" action triggers a reboot call
echo '{"status":{"staged":{"image":{"imageDigest":"sha256:ddd"}}}}' > "$MOCK_BOOTC_JSON"
MOCK_ACTION=restart "$script"; grep -q reboot "$work/log" || fail "restart action did not reboot"

# 6. Held back by installed apps: told once for each set of them
printf 'com.example.App\tlibgone.so.1\n' > "$work/blocked"
before=$(calls); "$script"; "$script"; [ "$(calls)" = $((before + 1)) ] || fail "blocked update not told exactly once"

echo "ok"
