#!/bin/bash
# Fails if main would still build on its own: its nightly or next build would take `latest` and the release tag back
# from the upgrade image, and Oculus Desktop computers that had not upgraded yet would never be offered it.
# Usage: check-main.sh <main's build workflow>
set -euo pipefail
file=${1:?workflow file}
[ -s "$file" ] || { echo "check-main: no workflow to read" >&2; exit 1; }
triggers=$(awk '/^on:/ { on = 1; next } /^[^ #]/ { on = 0 } on && /^  (push|schedule|repository_dispatch):/ \
    { sub(/:.*/, ""); printf "%s ", $1 }' "$file")
if [ -n "$triggers" ]; then
    echo "check-main: main still builds on: $triggers" >&2
    exit 1
fi
