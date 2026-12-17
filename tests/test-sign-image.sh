#!/bin/bash
# ci/sign-image.sh against a fake cosign: what gets signed, and when publishing must stop.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/os/rootfs/usr/share/oculus/keys" "$tmp/os/rootfs/etc/containers"
cat > "$tmp/bin/cosign" <<'FAKE'
#!/bin/bash
echo "$*" >> "$LOG"
[ "$1" != verify ] || [ -z "${FAIL_VERIFY:-}" ]
FAKE
chmod +x "$tmp/bin/cosign"

image="registry.example/os@sha256:0123"
run() { LOG="$tmp/log" PATH="$tmp/bin:$PATH" OCULUS_ROOT="$tmp/os" "$root/ci/sign-image.sh" "$image" >/dev/null 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }

# No key, no policy yet: keyless only
: > "$tmp/log"; COSIGN_PRIVATE_KEY= run || fail "keyless release refused"
[ "$(cat "$tmp/log")" = "sign --yes $image" ] || fail "keyless release ran: $(cat "$tmp/log")"

# The image enforces signatures: no key or no public key stops the release
touch "$tmp/os/rootfs/etc/containers/policy.json"
if COSIGN_PRIVATE_KEY= run; then fail "released without a key"; fi
if COSIGN_PRIVATE_KEY=k run; then fail "released without a public key"; fi

# Both signatures, then verification
touch "$tmp/os/rootfs/usr/share/oculus/keys/oculus-os.pub"
: > "$tmp/log"; COSIGN_PRIVATE_KEY=k run || fail "signed release refused"
grep -qx "sign --yes --key env://COSIGN_PRIVATE_KEY $image" "$tmp/log" || fail "no key signature"
grep -q "^verify --key .*oculus-os.pub $image\$" "$tmp/log" || fail "not verified"

if COSIGN_PRIVATE_KEY=k FAIL_VERIFY=1 run; then fail "released a signature that does not verify"; fi
image="registry.example/os:latest"
if COSIGN_PRIVATE_KEY=k run; then fail "signed a tag"; fi
echo "test-sign-image: ok"
