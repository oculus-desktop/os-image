#!/bin/bash
# The admin rule must exist and name the calling wheel member as the identity that authenticates.
set -eu
rule="$(dirname "$0")/../rootfs/etc/polkit-1/rules.d/48-oculus-admin.rules"
grep -q 'polkit.addAdminRule' "$rule"
grep -q 'subject.isInGroup("wheel")' "$rule"
grep -q 'return \["unix-user:" + subject.user\]' "$rule"
if command -v node >/dev/null; then
    # syntax check with a stub polkit
    node -e '
      const fs = require("fs"); let admin;
      const polkit = { addAdminRule: f => { admin = f; } };
      eval(fs.readFileSync(process.argv[1], "utf8"));
      const r = admin({id: "org.freedesktop.timedate1.set-time"}, {user: "alice", isInGroup: g => g === "wheel"});
      if (JSON.stringify(r) !== JSON.stringify(["unix-user:alice"])) { console.error("unexpected", r); process.exit(1); }
      if (admin({id: "x"}, {user: "bob", isInGroup: () => false}) !== undefined) process.exit(1);
    ' "$rule"
fi
echo "ok: polkit admin rule"

# Tailscale: status needs no prompt, enable/disable ask an administrator, nothing else is allowed
ts="$(dirname "$0")/../rootfs/etc/polkit-1/rules.d/53-oculus-tailscale.rules"
grep -q 'subject.isInGroup("wheel")' "$ts"
if command -v node >/dev/null; then
    node -e '
      const fs = require("fs"); let rule;
      const polkit = { addRule: f => { rule = f; }, Result: { YES: "yes", AUTH_ADMIN_KEEP: "auth" } };
      eval(fs.readFileSync(process.argv[1], "utf8"));
      const act = c => ({ id: "org.freedesktop.policykit.exec", lookup: k => k === "program" ? "/usr/libexec/oculus-tailscale" : c });
      const sub = { active: true, local: true, isInGroup: g => g === "wheel" };
      const run = (c, s) => rule(act("/usr/libexec/oculus-tailscale " + c), s || sub);
      if (run("status") !== "yes" || run("enable") !== "auth" || run("disable") !== "auth") process.exit(1);
      if (run("enable --evil") !== undefined || run("enable", { active: true, local: true, isInGroup: () => false }) !== undefined) process.exit(1);
    ' "$ts"
fi
echo "ok: polkit tailscale rule"
