#!/bin/bash
# Fails when an agent skill names something the system does not have. Runs in the image build, or on any Oculus system:
# check-agent-skills.sh [SKILLS_DIR]
set -eu
dir=${1:-/usr/share/oculus/skills}
# An oculus-agent from before the skills
[ -d "$dir" ] || { echo "no agent skills in $dir; nothing to check"; exit 0; }
bad=0
missing() { echo "agent skills: $1" >&2; bad=1; }

# The first word of each line in a sh block is a command the system must have
commands=$(awk 'FNR == 1 { sh = 0; more = 0 } /^```/ { sh = ($0 == "```sh"); next } sh { if (!more) print; more = /\\$/ }' "$dir"/*/*.md \
    | sed -E 's/^[[:space:]]*//; s/^sudo +//' | grep -vE '^(#|$|[A-Za-z_][A-Za-z0-9_]*=)' | awk '{ print $1 }' | sort -u)
for c in $commands; do
    case "$c" in
        # Fetched on first use, or a skill's own script
        node|python|cargo|go|./*|\$*) continue ;;
    esac
    command -v "$c" >/dev/null || missing "no command $c"
done

# Every oculus-* program a skill names
for c in $(grep -rhoE '`oculus-(dev|vm|agent|coredump-debug|toolbox-enter)\b' "$dir" | tr -d '`' | sort -u); do
    command -v "$c" >/dev/null || missing "no command $c"
done

# Settings schemas: in `S=schema`, after a gsettings verb, or in backticks
schemas=$(gsettings list-schemas)
for s in $(grep -rhoE '(^S=|gsettings (get|set|reset|list-recursively|list-keys|range|describe) |`)(io\.elementary|org\.gnome)\.[A-Za-z0-9._-]+' "$dir" \
        | grep -oE '(io\.elementary|org\.gnome)\.[A-Za-z0-9._-]+' | sed 's/[.]$//' | sort -u); do
    # Ends in a wildcard in the text: some schema must start with it
    printf '%s\n' "$schemas" | grep -qE "^${s//./\\.}(\.|$)" && continue
    case "$s" in
        # Relocatable, so not listed; and D-Bus interfaces
        org.gnome.settings-daemon.plugins.media-keys.custom-keybinding*|io.elementary.pantheon.AccountsService) continue ;;
    esac
    missing "no settings schema $s"
done

# Files and folders of the system
for p in $(grep -rhoE '/usr/(share|bin|libexec)/[A-Za-z0-9._/-]+' "$dir" | sed 's/[./]*$//' | sort -u); do
    [ -e "$p" ] || missing "no file $p"
done

[ "$bad" = 0 ] && echo "agent skills match the system"
exit "$bad"
