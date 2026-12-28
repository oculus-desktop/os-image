#!/bin/bash
# ci/ensure-tier.sh rebuilds tier 1 when the package versions that would go into it, or the scripts that add files,
# change, and not when only the Containerfile does. podman and the rechunk are stand-ins.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/repo"; cp -r "$root/ci" "$root/nvidia" "$root/drivers" "$root/Containerfile" "$tmp/repo/"
printf '#!/bin/bash\necho sha256:test >"$3"\n' >"$tmp/repo/ci/rechunk.sh"
cat >"$tmp/bin/podman" <<'P'
#!/bin/bash
case "$1 $*" in
    "build "*) ;;
    "run "*"cat /tier1/versions") cat "$STATE/versions" ;;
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

printf 'one-1\ntwo-1\n' >"$tmp/versions"
expect "rebuilding tier 1: no published tier 1" "$(run)"
expect "tier 1 unchanged" "$(run)"
echo '# a comment' >>"$tmp/repo/Containerfile"
expect "tier 1 unchanged" "$(run)"
printf 'one-2\ntwo-1\n' >"$tmp/versions"
expect "rebuilding tier 1: package versions or scripts changed" "$(run)"
printf 'one-2\n' >"$tmp/versions"
expect "rebuilding tier 1: package versions or scripts changed" "$(run)"
echo '# edited' >>"$tmp/repo/drivers/install.sh"
expect "rebuilding tier 1: package versions or scripts changed" "$(run)"
echo "ok: tier 1 follows the package versions and the scripts"
