#!/bin/bash
# CI: make sure the Flatpak seed artifact (stage flatpak-seed-artifact: only /usr/lib/oculus/flatpak-seed) is
# published and current. It is a sibling of the Oculus layers: it depends on tier 1 and on the default apps, never on
# the Oculus RPMs, so it is rebuilt only when preinstall.list, the seed stage or the apps' published images change.
#
# Fingerprint (label org.oculus.seed.intent): seed stage text + the three files it copies + the OCI digests of the
# default apps and their runtimes in the Oculus Flatpak remote index.
# Outputs: seed (image@digest to pass as FLATPAK_SEED, empty = build in place), seed_rebuilt
# Env: IMAGE, CHANNEL, CAN_PUSH, TIER (output of ensure-tier.sh), FORCE
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/.."
. "$here/lib.sh"
repo="$IMAGE-flatpak-seed"; channel="${CHANNEL:-dev}"

if [ -z "${CAN_PUSH:-}" ] || [ -z "${TIER:-}" ]; then
    echo "seed: not publishing in this run, it is built inside the final build" >&2
    emit seed ""; emit seed_rebuilt false; exit 0
fi

stage="$(awk '/^# Flatpak seed \(sibling/{on=1} /^# TIER 2/{on=0} on' "$root/Containerfile")"
[ -n "$stage" ] || { echo "cannot find the seed stage of the Containerfile" >&2; exit 1; }
# Digests of the default apps and runtimes in the remote's OCI index (a failed fetch fails the job, never "unchanged")
apps="$(python3 -I - "$root/rootfs/usr/share/oculus/preinstall.list" <<'PY'
import json, re, sys, urllib.request
ids = {l.split()[0] for l in open(sys.argv[1]) if l.strip() and not l.lstrip().startswith('#')}
url = "https://flatpakrepo.oculusdesktop.com/index/static?architecture=amd64&os=linux"
idx = json.load(urllib.request.urlopen(url, timeout=60))
rows = []
for r in idx["Results"]:
    for im in r.get("Images", []):
        ref = im.get("Labels", {}).get("org.flatpak.ref", "")
        app = ref.split("/")[1] if ref.count("/") >= 3 else ""
        is_runtime = ref.startswith("runtime/") and not re.search(r"\.(Sdk|Debug|Sources|Docs)\b", ref)
        if app in ids or is_runtime:
            rows.append(f'{ref} {im["Digest"]}')
if not any(r.split("/")[0] == "app" for r in rows):
    sys.exit("no default app found in the Flatpak index")
print("\n".join(sorted(rows)))
PY
)"
intent="$( { printf '%s\n' "$stage" "$TIER" "$apps"
             cat "$root/rootfs/etc/flatpak/remotes.d/oculus.flatpakrepo" "$root/rootfs/etc/flatpak/installations.d/oculus-seed.conf" \
                 "$root/rootfs/usr/share/oculus/preinstall.list"; } | fp)"
echo "seed intent fingerprint: $intent" >&2

rebuild=1
if [ "${FORCE:-}" != 1 ] && podman pull -q "$repo:$channel" >/dev/null 2>&1 \
   && [ "$(label "$repo:$channel" org.oculus.seed.intent)" = "$intent" ]; then rebuild=0; fi
if [ "$rebuild" = 0 ]; then
    echo "seed unchanged, reusing $(repo_digest "$repo:$channel")" >&2
    emit seed "$(repo_digest "$repo:$channel")"; emit seed_rebuilt false; exit 0
fi

echo "rebuilding the Flatpak seed" >&2
podman build --pull=always --timestamp 1 --target flatpak-seed-artifact --build-arg "FEDORA_TIER=$TIER" \
    --label "org.oculus.seed.intent=$intent" -t "$repo:ci" "$root" >&2
for t in "$channel" "$(date -u +%Y%m%d)-$channel"; do podman tag "$repo:ci" "$repo:$t"; done
push_retry --digestfile "$root/seed-digest" "$repo:$channel" >&2
push_retry "$repo:$(date -u +%Y%m%d)-$channel" >&2
emit seed "$repo@$(cat "$root/seed-digest")"; emit seed_rebuilt true
