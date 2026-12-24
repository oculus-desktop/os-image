#!/bin/bash
# Fail if the system holds a compiled program or library that no RPM owns. Run in the image build.
#   check-compiled-packaged.sh [directory...]
set -euo pipefail
[ $# -gt 0 ] || set -- /usr /etc /var/usrlocal /var/opt
dirs=()
for d in "$@"; do [ ! -d "$d" ] || dirs+=("$d"); done
owned=$(mktemp)
trap 'rm -f "$owned"' EXIT
# By inode, so that the same file under /lib and /usr/lib (or /sbin and /usr/bin) counts as one. Packages also list
# files that are not there (%ghost): stat's complaints about those are expected.
rpm -qa --qf '[%{FILENAMES}\n]' | { xargs -d '\n' stat -c '%d:%i' -- 2>/dev/null || true; } | sort -u > "$owned"
[ -s "$owned" ] || { echo "check-compiled-packaged: the package database lists no files" >&2; exit 1; }
found=()
while IFS= read -r -d '' file; do
    # ELF, or PE (EFI programs and kernels)
    case "$(head -c4 -- "$file" | od -An -tx1 | tr -d ' \n')" in
        7f454c46 | 4d5a*) found+=("$file") ;;
    esac
done < <(find "${dirs[@]}" -xdev -type f -printf '%D:%i %p\0' \
    | awk -v RS='\0' -v ORS='\0' -v list="$owned" 'BEGIN { RS = "\n"; while ((getline line < list) > 0) owned[line] = 1; RS = "\0" }
        { key = $1; sub(/^[^ ]+ /, ""); if (!(key in owned)) print }')
if [ ${#found[@]} -gt 0 ]; then
    echo "compiled files that no package owns (build them as packages in oculus-desktop/packages):" >&2
    printf '  %s\n' "${found[@]}" >&2
    exit 1
fi
