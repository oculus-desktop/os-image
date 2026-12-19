#!/bin/sh
# Usage: build.sh OUTPUT_DIR. Builds the migration service and runs its tests.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
mkdir -p "$out"
flags="--pkg posix --pkg gio-2.0 --pkg json-glib-1.0 --pkg sqlite3 --vapidir=$here --pkg sys -X -I$here
       -X -O2 -X -w -X -D_GNU_SOURCE"
# shellcheck disable=SC2086
valac $flags -o "$out/oculus-home-migrate" "$here/main.vala" "$here/migrate.vala" "$here/mover.vala" "$here/sys.c"
if [ -f "$here/test-gate.vala" ]; then
    # shellcheck disable=SC2086
    valac $flags -o "$out/test-gate" "$here/test-gate.vala" "$here/migrate.vala" "$here/mover.vala" "$here/sys.c"
    "$out/test-gate"
    rm "$out/test-gate"
fi
