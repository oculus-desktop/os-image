#!/usr/bin/env python3
# Oculus Desktop: find keyboard accelerators that two shortcuts claim at once.
#
# Reads GSettings schema files (*.gschema.xml) and override files, applies the [schema:Pantheon] overrides, and
# reports every accelerator bound by more than one key. Window manager, compositor, dock, panel and settings-daemon
# shortcuts all compete for the same keys, so they are checked as one namespace.
#
#   keybinding_conflicts.py [--allow FILE] [--extra FILE] PATH...
#
# PATH is a schema file, an override file (*.override, *.override.in) or a directory of them.
# --allow FILE   lines "accel  key  key" naming conflicts that already exist and are accepted ('#' comments)
# --extra FILE   lines "name accel" for shortcuts that are proposed but not in a schema yet
# Exit status 1 if there is a conflict that is not allowed.
import re
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

MODIFIERS = {
    "super": "Super", "primary": "Ctrl", "control": "Ctrl", "ctrl": "Ctrl", "alt": "Alt", "shift": "Shift",
    "meta": "Alt", "mod1": "Alt", "mod4": "Super", "hyper": "Hyper",
}
ACCEL = re.compile(r"^((?:<[A-Za-z0-9]+>)+)(\S+)$")


def normalize(accel):
    """'<Super><Shift>Left' and '<Shift><Super>left' both become 'Shift+Super+left'. None for non-accelerators."""
    m = ACCEL.match(accel.strip())
    if not m:
        return None
    mods = set()
    for mod in re.findall(r"<([A-Za-z0-9]+)>", m.group(1)):
        name = MODIFIERS.get(mod.lower())
        if name is None:
            return None
        mods.add(name)
    return "+".join(sorted(mods) + [m.group(2).lower()])


def parse_value(text):
    """Parses a GVariant string array such as ['<Super>a', '<Super>b'] without GLib."""
    return re.findall(r"'((?:[^'\\]|\\.)*)'", text)


def load_schema(path, keys):
    root = ET.parse(path).getroot()
    for schema in root.iter("schema"):
        schema_id = schema.get("id")
        for key in schema.findall("key"):
            if key.get("type") != "as":
                continue
            default = key.find("default")
            if default is None or default.text is None:
                continue
            keys[(schema_id, key.get("name"))] = parse_value(default.text)


def load_override(path, keys):
    section = None
    for line in Path(path).read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^\[(.+?)\]$", line)
        if m:
            section = m.group(1)
            continue
        if section is None or "=" not in line:
            continue
        schema_id, _, flavor = section.partition(":")
        if flavor and flavor != "Pantheon":
            continue
        name, _, value = line.partition("=")
        if (schema_id, name.strip()) in keys:
            keys[(schema_id, name.strip())] = parse_value(value)


def collect(paths):
    schemas, overrides = [], []
    for p in paths:
        p = Path(p)
        files = sorted(p.rglob("*")) if p.is_dir() else [p]
        for f in files:
            if f.is_dir():
                continue
            if f.name.endswith(".gschema.xml"):
                schemas.append(f)
            elif ".override" in f.name:
                overrides.append(f)
    return schemas, overrides


def main(argv):
    allow_file = extra_file = None
    paths = []
    it = iter(argv)
    for arg in it:
        if arg == "--allow":
            allow_file = next(it)
        elif arg == "--extra":
            extra_file = next(it)
        else:
            paths.append(arg)

    keys = {}
    schemas, overrides = collect(paths)
    for f in schemas:
        load_schema(f, keys)
    for f in overrides:
        load_override(f, keys)

    bound = defaultdict(set)
    for (schema_id, name), accels in keys.items():
        for accel in accels:
            norm = normalize(accel)
            if norm:
                bound[norm].add(f"{schema_id}:{name}")

    if extra_file:
        for line in Path(extra_file).read_text().splitlines():
            line = line.split("#", 1)[0].strip()
            if line:
                name, accel = line.split(None, 1)
                norm = normalize(accel)
                if norm is None:
                    print(f"not an accelerator in {extra_file}: {line}", file=sys.stderr)
                    return 2
                bound[norm].add(f"proposed:{name}")

    allowed = set()
    if allow_file:
        for line in Path(allow_file).read_text().splitlines():
            line = line.split("#", 1)[0].strip()
            if line:
                parts = line.split()
                allowed.add((parts[0], frozenset(parts[1:])))

    failures = 0
    for accel, owners in sorted(bound.items()):
        # A key listed twice in one shortcut's own list is not a conflict; two different shortcuts are
        if len(owners) < 2:
            continue
        if (accel, frozenset(owners)) in allowed:
            continue
        failures += 1
        print(f"conflict {accel}: {', '.join(sorted(owners))}")

    print(f"checked {len(keys)} shortcut keys from {len(schemas)} schemas and {len(overrides)} overrides: "
          f"{failures} conflict(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
