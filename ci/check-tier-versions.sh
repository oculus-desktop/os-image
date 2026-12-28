#!/bin/bash
# Fail when tier 1 holds a package version that ci/resolve-tier.py did not foresee: the rebuild check hashes its list.
# Usage: check-tier-versions.sh <versions file>
set -euo pipefail
expected="${1:?versions file}"
unexpected="$(rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH} %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}.rpm %{NAME} %{SOURCERPM}\n' \
    | awk 'NR == FNR { seen[$1]; next }
           $3 != "gpg-pubkey" && $4 !~ /^kernel-[0-9]/ && !($1 in seen) && !($2 in seen) { print $1 }' "$expected" -)"
if [ -n "$unexpected" ]; then
    printf 'tier 1 has packages that were not resolved:\n%s\n' "$unexpected" >&2
    exit 1
fi
