#!/bin/bash
# ci/ensure-tier.sh rebuilds tier 1 when the Fedora packages the Oculus RPMs pull in change, not whenever the list of
# Oculus RPMs does. podman and the rechunk are stand-ins.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/repo"; cp -r "$root/ci" "$root/nvidia" "$root/drivers" "$root/Containerfile" "$tmp/repo/"
printf '#!/bin/bash\necho sha256:test >"$3"\n' >"$tmp/repo/ci/rechunk.sh"
cat >"$tmp/bin/podman" <<'P'
#!/bin/bash
case "$1 $*" in
    "build "*) ;;
    "run "*"cat /closure.txt") cat "$STATE/closure" ;;
    "run "*) echo "Nothing to do." ;;
    "pull "*) [ -f "$STATE/intent" ] ;;
    "image "*RepoDigests*) echo "example/base@sha256:published" ;;
    "image "*) cat "$STATE/intent" ;;
esac
P
chmod +x "$tmp/bin/podman"

run() { # prints the log; keeps the fingerprint the "published" tier would then carry
    local log
    log="$(STATE="$tmp" PATH="$tmp/bin:$PATH" IMAGE=example CAN_PUSH=1 GITHUB_OUTPUT="$tmp/out" KERNEL_VERSION=k NVIDIA_VERSION=n \
        NVIDIA_AKMODS=a UBLUE_AKMODS=u BASE_DIGEST=b bash -c 'cd "$1" && ci/ensure-tier.sh' _ "$tmp/repo" 2>&1)" || { echo "$log"; return 1; }
    sed -n 's/^tier 1 intent fingerprint: //p' <<<"$log" >"$tmp/intent"
    echo "$log"
}
expect() { grep -q "$1" <<<"$2" || { echo "FAIL: expected '$1' in:"; echo "$2"; exit 1; }; }

printf 'one\ntwo\n' >"$tmp/closure"
expect "rebuilding tier 1: no published tier 1" "$(run)"
expect "tier 1 unchanged" "$(run)"
sed -i 's/oculus-afterimage oculus-release/oculus-afterimage oculus-another oculus-release/' "$tmp/repo/Containerfile"
grep -q oculus-another "$tmp/repo/Containerfile"
expect "tier 1 unchanged" "$(run)"
printf 'one\ntwo\nthree\n' >"$tmp/closure"
expect "rebuilding tier 1: inputs changed" "$(run)"
sed -i 's/^RUN dnf -y upgrade --exclude/RUN dnf -y --refresh upgrade --exclude/' "$tmp/repo/Containerfile"
expect "rebuilding tier 1: inputs changed" "$(run)"
echo "ok: tier 1 follows the Fedora package list and its own stage"
