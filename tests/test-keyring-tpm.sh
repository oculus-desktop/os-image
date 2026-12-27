#!/bin/bash
# The greetd PAM stack and SELinux module that put the login keyring behind the TPM (oculus-desktop/oculus-keyring).
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)/rootfs"
pam="$root/etc/pam.d/greetd"
line() { grep -nE "$1" "$pam" | head -1 | cut -d: -f1; }

system_auth="$(line '^auth +substack +system-auth')"
hook="$(line '^auth +optional +pam_exec\.so expose_authtok /usr/libexec/oculus-keyring-pam-auth$')"
oo7_auth="$(line '^-auth +optional +pam_oo7\.so')"
# The hook needs the verified password, and must run before the keyring is touched
[ "$system_auth" -lt "$hook" ] && [ "$hook" -lt "$oo7_auth" ]

# success=1 jumps over exactly the next line, which has to be pam_oo7: a password would override the TPM key
skip="$(line '^session +\[success=1 default=ignore\] +pam_exec\.so quiet quiet_log /usr/libexec/oculus-keyring skip-pam-oo7$')"
oo7_session="$(line '^-session +optional +pam_oo7\.so auto_start')"
[ "$((skip + 1))" -eq "$oo7_session" ]

# The vault mark is made only once a session opens, which a wrong password never gets to. The hook has to run
# before pam_selinux sets the person's context, which may not execute it.
selinux_close="$(line '^session +required +pam_selinux\.so close')"
vault="$(line '^session +optional +pam_exec\.so quiet quiet_log /usr/libexec/oculus-keyring-pam-auth$')"
selinux_open="$(line '^session +required +pam_selinux\.so open')"
[ "$selinux_close" -lt "$vault" ] && [ "$vault" -lt "$selinux_open" ]

grep -q '"/usr/libexec/oculus-keyring-pam-auth" file (system_u object_r xdm_unconfined_exec_t' \
    "$root/usr/share/oculus/selinux/oculus-keyring.cil"
echo "ok: keyring PAM stack"
