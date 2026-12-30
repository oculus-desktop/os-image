#!/bin/bash
# The upgrade image's publishing checks (splash/ci), against stand-ins for the registry, cosign and the Flatpak remote.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/images"
failures=0

check() { # <what> <expected status> <text expected in the output> <command...>
    local what=$1 want=$2 text=$3 output status
    shift 3
    output=$("$@" 2>&1); status=$?
    if [ "$status" != "$want" ] || ! grep -qF -- "$text" <<<"$output"; then
        echo "FAIL $what: status $status, wanted $want with '$text':"; sed 's/^/    /' <<<"$output"
        failures=$((failures + 1))
    fi
}

# skopeo answers from a file named after the reference
cat > "$work/bin/skopeo" <<'STUB'
#!/bin/sh
for last; do :; done
file=$IMAGES/$(printf %s "${last#docker://}" | tr '/:@' '___')
[ -f "$file" ] && cat "$file"
STUB
cat > "$work/bin/cosign" <<'STUB'
#!/bin/sh
[ -z "${UNSIGNED:-}" ]
STUB
cat > "$work/bin/curl" <<'STUB'
#!/bin/sh
cat "$IMAGES/index"
STUB
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" IMAGES="$work/images" GITHUB_OUTPUT=/dev/stdout

image() { # <reference> <digest> <labels as JSON>
    jq -n --arg d "$2" --argjson l "$3" '{Digest: $d, Labels: $l}' > "$IMAGES/$(printf %s "$1" | tr '/:@' '___')"
}
frozen=$(cat "$root/nvidia/frozen-driver")
oculus=ghcr.io/oculus-desktop/os-image
ublue=ghcr.io/ublue-os/akmods-nvidia-open
mirror=ghcr.io/oculus-desktop/akmods-nvidia-open
oculus_labels() { jq -nc --arg k "$1" --arg n "$2" '{"org.oculus.kernel.version": $k, "org.oculus.nvidia.version": $n}'; }
akmods_labels() {
    jq -nc --arg k "$1" --arg n "3:$2-2.fc45" \
        '{"ostree.linux": $k, "io.github.ublue-os.akmods.fingerprint-inputs": ({nvidia_akmod_evr: $n} | tojson)}'
}
select_sh=$root/splash/ci/select.sh

image "$oculus:latest" sha256:aaa "$(oculus_labels 7.3.11 "$frozen")"
image "$ublue:main-45-7.3.11" sha256:u11 "$(akmods_labels 7.3.11 "$frozen")"
check "universal blue's packages" 0 "nvidia_akmods=$ublue@sha256:u11" "$select_sh"
check "the Oculus image is pinned" 0 "oculus_image=$oculus@sha256:aaa" "$select_sh"

image "$ublue:main-45-7.3.11" sha256:u12 "$(akmods_labels 7.3.11 999.1)"
image "$mirror:frozen-$frozen" sha256:m11 "$(akmods_labels 7.3.11 "$frozen")"
check "our copy once they move on" 0 "nvidia_akmods=$mirror@sha256:m11" "$select_sh"
image "$mirror:frozen-$frozen" sha256:m10 "$(akmods_labels 7.3.10 "$frozen")"
check "no packages for the kernel" 1 "no NVIDIA $frozen packages" "$select_sh"

image "$oculus:latest" sha256:bbb "$(oculus_labels 7.3.11 999.1)"
check "a driver past the freeze" 1 "not the frozen" "$select_sh"

image "$oculus:latest" sha256:splash '{"org.oculus.upgrade.base": "sha256:aaa"}'
image "$oculus@sha256:aaa" sha256:aaa "$(oculus_labels 7.3.11 "$frozen")"
image "$ublue:main-45-7.3.11" sha256:u11 "$(akmods_labels 7.3.11 "$frozen")"
check "built again after publishing" 0 "oculus_image=$oculus@sha256:aaa" "$select_sh"

order=$root/splash/ci/check-order.sh
orbylis=ghcr.io/orbylis/os-image:27.0
orbylis_labels() { # <package lines>
    jq -nc --arg p "$(printf '%b' "$1" | gzip -n | base64 -w0)" \
        '{"org.orbylis.packages": $p, "org.orbylis.nvidia.version": "620.85.02"}'
}
all='orbylis-greeter 27.0-24.fc45\norbylis-migrate 27.0-22.fc45\norbylis-upgrade 27.0-18.fc45\n'
extension() { printf '{"Labels":{"org.flatpak.ref":"runtime/org.fedoraproject.Platform.%s.nvidia-620-85-02/x86_64/1.4"}}' "$1"; }
echo "{\"Results\":[{\"Images\":[$(extension GL),$(extension GL32)]}]}" > "$IMAGES/index"
image "$orbylis" sha256:ooo "$(orbylis_labels "$all")"
check "everything published" 0 "ready: ghcr.io/orbylis/os-image@sha256:ooo" "$order"
check "not signed" 1 "not signed" env UNSIGNED=1 "$order"
image "$orbylis" sha256:ooo "$(orbylis_labels 'orbylis-greeter 27.0-23.fc45\n')"
check "no migration tool" 1 "has no orbylis-migrate" "$order"
check "old login screen" 1 "release 23, not 24" "$order"
image "$orbylis" sha256:ooo "$(orbylis_labels 'orbylis-greeter 27.0-24.fc45\norbylis-migrate 27.0-18.fc45\norbylis-upgrade 27.0-18.fc45\n')"
check "a migration tool that leaves the old apps" 1 "has orbylis-migrate release 18, not 22" "$order"
image "$orbylis" sha256:ooo "$(orbylis_labels "$all")"
echo "{\"Results\":[{\"Images\":[$(extension GL)]}]}" > "$IMAGES/index"
check "no 32-bit extension" 1 "no GL32 extension" "$order"
check "no image" 1 "is not published" env ORBYLIS_IMAGE=ghcr.io/orbylis/os-image:28.0 "$order"

main=$root/splash/ci/check-main.sh
printf 'name: x\non:\n  push:\n    branches: [main]\n  schedule:\n    - cron: "0 6 * * *"\n  workflow_dispatch:\njobs:\n' > "$work/on.yml"
check "main still building" 1 "push schedule" "$main" "$work/on.yml"
printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  push:\n' > "$work/off.yml"
check "main stopped" 0 "" "$main" "$work/off.yml"
check "nothing to read" 1 "no workflow" "$main" "$work/none.yml"

# The workflow on this branch runs by hand only, and does not publish unless asked
workflow=$root/.github/workflows/build-and-push.yml
check "by hand only" 0 "" "$main" "$workflow"
check "publishing is off by default" 0 "default: false" grep -A3 '^      publish:' "$workflow"

[ "$failures" = 0 ] && echo "ok" || exit 1
