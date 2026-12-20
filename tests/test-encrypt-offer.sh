#!/usr/bin/bash
# Who can agree at the login screen to encrypting the disk, and what a child can and cannot do there (ADR 0028).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
OFFER="$root/rootfs/usr/libexec/oculus-encrypt-offer" LIB="$root/rootfs/usr/lib/oculus" WORK="$work" python3 -B - <<'PY'
import importlib.machinery, importlib.util, os, sys, types

sys.path.insert(0, os.environ["LIB"])
loader = importlib.machinery.SourceFileLoader("offer", os.environ["OFFER"])
offer = importlib.util.module_from_spec(importlib.util.spec_from_loader("offer", loader))
loader.exec_module(offer)
work = os.environ["WORK"]

hashed = offer.libcrypt().crypt(b"right horse", b"$6$testsalt$").decode()

groups = {"wheel": ["parent-alex", "parent-locked"], offer.PARENTS: ["parent-alex", "parent-locked"]}
accounts = {"parent-alex": "Alex Doe (Remote Administrator)", "parent-locked": "", "sam": "Sam,,,"}
offer.members = lambda group: set(groups.get(group, []))
offer.pwd = types.SimpleNamespace(getpwnam=lambda user: types.SimpleNamespace(pw_gecos=accounts[user]))
offer.HOMED_RECORDS = work + "/home"
offer.homed_record = lambda user: {"realName": "Kit", "memberOf": ["wheel"] if user == "kit" else []} \
    if os.path.exists(f"{offer.HOMED_RECORDS}/{user}.identity") else None
offer.SHADOW = work + "/shadow"
offer.RUN = work
# The word list is in the image, not on the machine that runs the tests
wordlist = os.path.join(os.environ["LIB"], "../../share/oculus/wordlist/eff_large_wordlist.txt")
generate = offer.recovery_words.generate
offer.recovery_words.generate = lambda: generate(wordlist)
offer.WRONG_PASSWORD_DELAY = 0
os.mkdir(offer.HOMED_RECORDS)
open(offer.HOMED_RECORDS + "/child.identity", "w").close()
with open(offer.SHADOW, "w") as handle:
    handle.write(f"parent-alex:{hashed}:1::::::\nparent-locked:!{hashed}:1::::::\nsam:{hashed}:1::::::\n")

marker = work + "/skipped"
parent = {"user": "parent-alex", "password": "right horse"}

def record(content):
    with open(marker, "w") as handle:
        handle.write(content)

# A child's computer: the only homed account is supervised, so only parents can agree
assert [e["user"] for e in offer.approvers()] == ["parent-alex", "parent-locked"], offer.approvers()
assert offer.approvers()[0] == {"user": "parent-alex", "name": "Alex Doe", "parent": True}
assert offer.approvers()[1]["name"] == "parent-locked"
assert offer.parents_only()
assert offer.is_administrator("parent-alex", "right horse")
assert not offer.is_administrator("parent-alex", "wrong")
assert not offer.is_administrator("parent-locked", "right horse")
assert not offer.is_administrator("sam", "right horse"), "not an administrator"
assert not offer.is_administrator("child", "right horse")

assert offer.handle(None, {"op": "key"}) == {"error": "password"}
assert offer.handle(None, {"op": "key", "user": "parent-alex", "password": "wrong"}) == {"error": "password"}
assert len(offer.handle(None, {"op": "key", **parent})["key"].split()) == 20

# A skip left by an earlier build, or by an empty boot passphrase, does not count; nor does a child's "not now"
record("")
assert not offer.skipped(marker)
os.unlink(marker)
assert offer.skip(marker, {}) == {"ok": True} and not os.path.exists(marker)
assert offer.skip(marker, {"user": "parent-alex", "password": "wrong"}) == {"error": "password"}
assert not os.path.exists(marker)
assert offer.skip(marker, parent) == {"ok": True} and offer.skipped(marker)

# With an administrator of its own, any skip counts, and the key needs no one's password
os.unlink(marker)
groups["wheel"].append("sam")
assert [e["user"] for e in offer.approvers()] == ["sam", "parent-alex", "parent-locked"]
assert offer.approvers()[0] == {"user": "sam", "name": "Sam", "parent": False}
assert not offer.parents_only()
assert offer.skip(marker, {}) == {"ok": True} and offer.skipped(marker)
record("")
assert offer.skipped(marker)
assert "key" in offer.handle(None, {"op": "key"})

# A homed administrator is one by its record, and is checked by homed, not by /etc/shadow
open(offer.HOMED_RECORDS + "/kit.identity", "w").close()
assert offer.approvers()[0] == {"user": "kit", "name": "Kit", "parent": False}
offer.homed_password = lambda user, password: (user, password) == ("kit", "homed one")
assert offer.is_administrator("kit", "homed one")
assert not offer.is_administrator("kit", "right horse")
print("encrypt-offer: ok")
PY
