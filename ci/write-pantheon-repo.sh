#!/bin/sh
# Writes the build-time dnf repo definition for the bind-mounted pantheon-repo (/localrepo). The RPMs and the repodata
# must be signed with the packages key (docs/adr/0034-signed-packages.md); the public key is read from the checkout,
# never from the repo it verifies. PANTHEON_REPO_GPGCHECK=0 is only for a local test against an unsigned repo.
set -eu
key=/oculus-keys/oculus-packages.gpg
if [ "${PANTHEON_REPO_GPGCHECK:-1}" = 0 ]; then
    echo "write-pantheon-repo: signature checks are OFF (local test build)" >&2
    check='gpgcheck=0'
else
    test -s "$key"
    check="gpgcheck=1
repo_gpgcheck=1
gpgkey=file://$key"
fi
cat > /etc/yum.repos.d/oculus-pantheon.repo <<REPO
[oculus-pantheon]
name=Oculus Pantheon (build-time)
baseurl=file:///localrepo
enabled=1
$check
REPO
