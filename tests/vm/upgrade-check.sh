#!/bin/bash
# In a throwaway bootc VM: upgrades held back by what apps need, against a registry of its own. Needs fake-registry.py
# beside it, this tree's rootfs files installed (oculus-upgrade-check, oculus-bootc-upgrade, the status snapshot and the
# stage-only drop-in), oculus-app-services with its setup.sh run and its dummy app approved (tests/vm/app.sh there).
# It points the system's image reference at the fake registry and back; nothing is ever staged.
here=$(dirname "$(readlink -f "$0")")
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-400)"; fi; }
upgrade_check=/usr/libexec/oculus-upgrade-check
blocked=/run/oculus/upgrade-blocked
compgen -G "/var/lib/oculus-services/apps/com.example.App/current" >/dev/null || { echo "approve the dummy app first"; exit 1; }
W=/var/tmp/upgrade-test; rm -rf $W; mkdir -p $W/images

origin=$(bootc status --format=json | jq -r .spec.image.image)
cp /etc/containers/policy.json $W/policy.saved
# (mutate-in-place writes the origin, and doesn't make /sysroot writable for that itself)
reference() { unshare -m sh -c 'mount -o remount,rw /sysroot && bootc switch --mutate-in-place --transport registry "$1"' _ "$1" >/dev/null; }
to() { reference "localhost:5000/os:$1"; }
restore() {
    systemctl stop oas-test-registry 2>/dev/null
    reference "$origin" 2>/dev/null
    cp $W/policy.saved /etc/containers/policy.json
    rm -f /etc/containers/registries.conf.d/99-upgrade-test.conf
}
trap restore EXIT
printf '[[registry]]\nlocation="localhost:5000"\ninsecure=true\n' >/etc/containers/registries.conf.d/99-upgrade-test.conf
jq '.transports.docker["localhost:5000"] = [{"type": "insecureAcceptAnything"}]' $W/policy.saved >/etc/containers/policy.json

# What this very system has, as the image build records it
oculus-app-access provides >$W/provides
check list-of-a-real-system bash -c "grep -q '^version ' $W/provides && grep -qx 'library libglib-2.0.so.0' $W/provides && grep -qx 'program /usr/bin/btrfs' $W/provides"
label() { printf '{"org.oculus.provides": "%s"}' "$(gzip -9n | base64 -w0)" >$W/images/$1.json; }
label full <$W/provides
grep -vx 'program /usr/bin/btrfs' $W/provides | label without-btrfs
echo '{}' >$W/images/silent.json

registry() { systemd-run --quiet --collect --unit=oas-test-registry /usr/bin/python3 "$here/fake-registry.py" $W/images; sleep 1; }
registry
says() { local want=$1 text=$2 out; if out=$($upgrade_check 2>&1); then echo "allowed: $out"; return 1; fi; grep -q "$text" <<<"$out" || { echo "$out"; return 1; }; }

to full
check reference-changed bash -c 'bootc status --format=json | jq -e ".spec.image.image == \"localhost:5000/os:full\""'
check same-content-allowed $upgrade_check

to without-btrfs
check blocked-and-named says blocked "com.example.App (needs /usr/bin/btrfs)"
check blocked-list-written bash -c "[ \"\$(cut -f1 $blocked)\" = com.example.App ] && [ \$(stat -c %a $blocked) = 644 ]"
check settings-helper-refuses bash -c 'out=$(/usr/libexec/oculus-bootc-upgrade 2>&1) && exit 1; grep -q "uninstall these apps first" <<<"$out" || { echo "$out"; false; }'
since=$(date '+%Y-%m-%d %H:%M:%S'); sleep 1
systemctl start bootc-fetch-apply-updates.service; sleep 2
check timer-skips bash -c "journalctl -u bootc-fetch-apply-updates --since '$since' -o cat | grep -qiE 'skipped|condition'"
check timer-said-why bash -c "journalctl -u bootc-fetch-apply-updates --since '$since' -o cat | grep -q 'com.example.App'"
check nothing-staged bash -c 'bootc status --format=json | jq -e ".status.staged == null"'
rm -f $blocked /run/oculus/bootc-check.*
check snapshot-runs /usr/libexec/oculus-bootc-status-snapshot --force-check
check snapshot-lists-apps grep -q com.example.App $blocked

to silent
check silent-image-refused says unknown "doesn't say what it includes"
check no-app-list-then test ! -e $blocked

systemctl stop oas-test-registry
check no-server-refused says offline "server didn't answer"
registry

to full
check allowed-again $upgrade_check
check list-cleared test ! -e $blocked
# Past the check, bootc itself takes over (and finds that the fake image is no system)
check helper-goes-on bash -c 'out=$(/usr/libexec/oculus-bootc-upgrade 2>&1); ! grep -q "Can.t update yet" <<<"$out"'

# With the app gone, the image that lacked what it needed is fine
to without-btrfs
mv /var/lib/flatpak/app/com.example.App $W/app; touch /var/lib/flatpak/.changed; sleep 5
check allowed-without-the-app $upgrade_check
mv $W/app /var/lib/flatpak/app/com.example.App; touch /var/lib/flatpak/.changed; sleep 5

echo "--- AVC"; journalctl -b --since -3min --no-pager | grep -E "avc: +denied" | grep -E "upgrade|bootc|oculus-app|skopeo" | grep -v bootupd | sed "s/.*avc: *//" | cut -c1-220 | sort -u | head -8
