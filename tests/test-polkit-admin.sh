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
