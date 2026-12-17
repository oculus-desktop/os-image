#!/bin/bash
# The shipped signature policy against a throwaway registry: what an installed system accepts and refuses.
# Needs podman and skopeo. Keys are made for the run; the shipped policy is used with the repository name and key
# paths pointed at the test's.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
name="oculus-policy-test-$$"
trap 'podman rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

podman run -d --rm --name "$name" -p 127.0.0.1::5000 docker.io/library/registry:2 >/dev/null
reg="localhost:$(podman port "$name" 5000/tcp | head -n1 | sed 's/.*://')"
for _ in $(seq 50); do curl -fsS "http://$reg/v2/" >/dev/null 2>&1 && break; sleep 0.2; done

echo pass > "$tmp/pass"
for k in primary backup stranger; do
    skopeo generate-sigstore-key --output-prefix "$tmp/$k" --passphrase-file "$tmp/pass" >/dev/null
done

mkdir "$tmp/registries.d"
printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$reg" > "$tmp/registries.d/test.yaml"
jq --arg repo "$reg/os-image" --arg a "$tmp/primary.pub" --arg b "$tmp/backup.pub" '
    .transports.docker as $d
    | .transports.docker[$repo] = ($d["ghcr.io/oculus-desktop/os-image"] | .[0].keyPaths = [$a, $b])
    | del(.transports.docker["ghcr.io/oculus-desktop/os-image"])
' "$root/rootfs/etc/containers/policy.json" > "$tmp/policy.json"

# push <repository:tag> [signing key]: a small image of its own, so each has its own digest
push() {
    mkdir -p "$tmp/ctx"
    echo "$1" > "$tmp/ctx/content"
    printf 'FROM scratch\nCOPY content /\n' > "$tmp/ctx/Containerfile"
    podman build -q -t "localhost/$name-img" "$tmp/ctx" >/dev/null
    local sign=()
    [ -z "${2:-}" ] || sign=(--sign-by-sigstore-private-key "$tmp/$2.private" --sign-passphrase-file "$tmp/pass")
    skopeo --registries.d "$tmp/registries.d" copy -q --dest-tls-verify=false "${sign[@]}" \
        "containers-storage:localhost/$name-img" "docker://$reg/$1"
    podman rmi "localhost/$name-img" >/dev/null
}
# pull <repository:tag>: as an installed system would, under the policy
pull() {
    rm -rf "$tmp/out"
    skopeo --policy "$tmp/policy.json" --registries.d "$tmp/registries.d" copy -q --src-tls-verify=false \
        "docker://$reg/$1" "dir:$tmp/out" >/dev/null 2>"$tmp/err"
}
accepts() { pull "$1" || { cat "$tmp/err" >&2; fail "refused $2"; }; }
refuses() { if pull "$1"; then fail "accepted $2"; fi; grep -qiE 'signature|rejected' "$tmp/err" || { cat "$tmp/err" >&2; fail "$2 failed for another reason"; }; }

push os-image:primary primary
push os-image:backup backup
push os-image:unsigned
push os-image:stranger stranger
push other/app:unsigned

accepts os-image:primary "an image signed with the primary key"
accepts os-image:backup "an image signed with the backup key"
refuses os-image:unsigned "an unsigned image"
refuses os-image:stranger "an image signed with another key"
accepts other/app:unsigned "another repository's unsigned image"
echo "test-signature-policy: ok"
