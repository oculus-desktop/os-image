#!/bin/bash
# Mock-based test for rootfs/usr/libexec/oculus-flatpak-extensions.
# Shims flatpak/dbus-run-session/modinfo on PATH and a fake PCI tree, and checks: listed extensions install once and a
# removed one stays removed, the hardware extensions follow the GPUs found, an NVIDIA driver bump installs the new GL
# extension, an unknown driver version is retried without failing, nothing touches the network when nothing changed,
# and a failed or unpublished install exits non-zero and is retried.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../rootfs/usr/libexec/oculus-flatpak-extensions"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/pci"

cat > "$work/bin/flatpak" <<'EOF'
#!/bin/bash
case "$1" in
  remote-ls) echo remote-ls >> "$MOCK_CALLS"; [ -n "${MOCK_OFFLINE:-}" ] && exit 1; cat "$MOCK_PUBLISHED" ;;
  info) grep -qx "${@: -1}" "$MOCK_INSTALLED" ;;
  install)
    ref="${@: -1}"; id="${ref%%//*}"
    echo "$ref" >> "$MOCK_CALLS"
    [ "$id" = "${MOCK_FAIL:-}" ] && exit 1
    echo "$id" >> "$MOCK_INSTALLED" ;;
esac
EOF
printf '#!/bin/bash\nshift\nexec "$@"\n' > "$work/bin/dbus-run-session"
printf '#!/bin/bash\nexit 1\n' > "$work/bin/modinfo"      # no NVIDIA module information unless a test sets a /proc file
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" MOCK_INSTALLED="$work/installed" MOCK_CALLS="$work/calls" MOCK_PUBLISHED="$work/published"
export OCULUS_EXTENSIONS_LIST="$work/list" OCULUS_PREINSTALL_STATE="$work/state" OCULUS_PCI_DEVICES="$work/pci" OCULUS_NVIDIA_PROC="$work/nvproc"
export OCULUS_SYSTEM_FLATPAK="$work/system" OCULUS_HOMES="$work/homes"
printf '# comment\n\next.one\next.two extra\n' > "$OCULUS_EXTENSIONS_LIST"
printf 'ext.one\tf45\next.two\tf45\norg.fedoraproject.Platform.VAAPI.Intel\tf45\norg.fedoraproject.Platform.VAAPI.nvidia\tf45\n' > "$MOCK_PUBLISHED"
printf 'org.fedoraproject.Platform.GL.nvidia-620-70-10\tf45\norg.fedoraproject.Platform.GL.nvidia-620-80-1\tf45\n' >> "$MOCK_PUBLISHED"
: > "$MOCK_INSTALLED"; : > "$MOCK_CALLS"
fail() { echo "FAIL: $*" >&2; exit 1; }
calls() { grep -v '^remote-ls$' "$MOCK_CALLS" | sort | tr '\n' ' '; }
reset() { : > "$MOCK_CALLS"; }
gpu() {   # gpu <n> <class> <vendor>
    mkdir -p "$work/pci/0000:00:0$1.0"; echo "$2" > "$work/pci/0000:00:0$1.0/class"; echo "$3" > "$work/pci/0000:00:0$1.0/vendor"
}

# --- no GPU of interest (a network card and an AMD display controller) ---
gpu 1 0x020000 0x8086; gpu 2 0x030000 0x1002
"$script" 2>/dev/null || fail "first run should succeed"
[ "$(calls)" = "ext.one//f45 ext.two//f45 " ] || fail "installs the listed extensions: $(calls)"
reset; "$script" 2>/dev/null || fail "second run"
[ ! -s "$MOCK_CALLS" ] || fail "nothing changed: no network, no installs ($(cat "$MOCK_CALLS"))"

# --- a removed extension stays removed ---
grep -vx ext.one "$MOCK_INSTALLED" > "$work/t"; mv "$work/t" "$MOCK_INSTALLED"
reset; "$script" 2>/dev/null || fail "run after removal"
[ ! -s "$MOCK_CALLS" ] || fail "a removed extension must not come back: $(cat "$MOCK_CALLS")"

# --- an Intel display controller appears (a network card with Intel's vendor id must not count) ---
gpu 3 0x030000 0x8086
reset; "$script" 2>/dev/null || fail "Intel GPU run"
[ "$(calls)" = "org.fedoraproject.Platform.VAAPI.Intel//f45 " ] || fail "Intel VA-API only: $(calls)"
reset; "$script" 2>/dev/null; [ ! -s "$MOCK_CALLS" ] || fail "Intel signature stored: $(cat "$MOCK_CALLS")"

# --- an NVIDIA GPU with a loaded driver ---
gpu 4 0x030200 0x10de
echo 'NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  620.70.10  Release Build' > "$OCULUS_NVIDIA_PROC"
reset; "$script" 2>/dev/null || fail "NVIDIA run"
[ "$(calls)" = "org.fedoraproject.Platform.GL.nvidia-620-70-10//f45 org.fedoraproject.Platform.VAAPI.nvidia//f45 " ] || fail "NVIDIA GL + VA-API: $(calls)"
reset; "$script" 2>/dev/null; [ ! -s "$MOCK_CALLS" ] || fail "NVIDIA signature stored: $(cat "$MOCK_CALLS")"

# --- the image update bumps the driver: the new GL extension installs, the unchanged ones do not ---
echo 'NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  620.80.1  Release Build' > "$OCULUS_NVIDIA_PROC"
reset; "$script" 2>/dev/null || fail "driver bump run"
[ "$(calls)" = "org.fedoraproject.Platform.GL.nvidia-620-80-1//f45 " ] || fail "only the new GL extension: $(calls)"

# --- NVIDIA GPU, driver version unknown: exit 0, signature not recorded, retried later ---
rm -f "$OCULUS_NVIDIA_PROC" "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig"; : > "$MOCK_INSTALLED"; reset
echo ext.one > "$MOCK_INSTALLED"; echo ext.two >> "$MOCK_INSTALLED"; echo org.fedoraproject.Platform.VAAPI.Intel >> "$MOCK_INSTALLED"
"$script" 2>/dev/null || fail "an unknown driver version is not a failure"
[ ! -e "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig" ] || fail "signature must not be recorded without the driver version"
echo 'NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  620.70.10  Release Build' > "$OCULUS_NVIDIA_PROC"
reset; "$script" 2>/dev/null || fail "retry once the driver is loaded"
[ "$(calls)" = "org.fedoraproject.Platform.GL.nvidia-620-70-10//f45 org.fedoraproject.Platform.VAAPI.nvidia//f45 " ] || fail "NVIDIA installed on retry: $(calls)"

# --- Steam installed by a user: Flathub's needs nothing from us, ours needs the 32-bit NVIDIA libraries ---
printf 'org.fedoraproject.Platform.GL32.nvidia-620-70-10\tf45\n' >> "$MOCK_PUBLISHED"
steam="$OCULUS_HOMES/someone/.local/share/flatpak/app/com.valvesoftware.Steam/current/active"
mkdir -p "$steam"
printf '[Application]\nruntime=org.freedesktop.Platform/x86_64/25.08\n' > "$steam/metadata"
reset; "$script" 2>/dev/null || fail "Flathub Steam run"
[ ! -s "$MOCK_CALLS" ] || fail "Flathub's Steam changes nothing: $(cat "$MOCK_CALLS")"
printf '[Application]\nruntime=com.oculusdesktop.Platform/x86_64/27.0\n' > "$steam/metadata"
reset; "$script" 2>/dev/null || fail "Oculus Steam run"
[ "$(calls)" = "org.fedoraproject.Platform.GL32.nvidia-620-70-10//f45 " ] || fail "32-bit NVIDIA for Oculus Steam: $(calls)"
# Lutris counts like Steam: with it (and no Steam) the 32-bit libraries stay wanted, with Flathub's they are not
rm -rf "$OCULUS_HOMES/someone/.local/share/flatpak/app/com.valvesoftware.Steam"
lutris="$OCULUS_HOMES/someone/.local/share/flatpak/app/net.lutris.Lutris/current/active"
mkdir -p "$lutris"
printf '[Application]\nruntime=org.freedesktop.Platform/x86_64/25.08\n' > "$lutris/metadata"
reset; "$script" 2>/dev/null || fail "Flathub Lutris run"
grep -q nvidia32=1 "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig" && fail "Flathub's Lutris needs no 32-bit libraries from us"
printf '[Application]\nruntime=com.oculusdesktop.Platform/x86_64/27.0\n' > "$lutris/metadata"
reset; "$script" 2>/dev/null || fail "Oculus Lutris run"
grep -q nvidia32=1 "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig" || fail "Oculus Lutris wants the 32-bit NVIDIA libraries"
reset; "$script" 2>/dev/null; [ ! -s "$MOCK_CALLS" ] || fail "32-bit signature stored: $(cat "$MOCK_CALLS")"
# The Epic Games Launcher counts too (alone: neither Steam nor Lutris)
rm -rf "$OCULUS_HOMES/someone/.local/share/flatpak/app/net.lutris.Lutris"
epic="$OCULUS_HOMES/someone/.local/share/flatpak/app/com.epicgames.launcher/current/active"
mkdir -p "$epic"
printf '[Application]\nruntime=org.gnome.Platform/x86_64/51\n' > "$epic/metadata"
reset; "$script" 2>/dev/null || fail "Flathub Epic run"
grep -q nvidia32=1 "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig" && fail "Flathub's Epic needs no 32-bit libraries from us"
printf '[Application]\nruntime=com.oculusdesktop.Platform/x86_64/27.0\n' > "$epic/metadata"
reset; "$script" 2>/dev/null || fail "Oculus Epic run"
grep -q nvidia32=1 "$OCULUS_PREINSTALL_STATE/gpu-extensions.sig" || fail "Oculus Epic wants the 32-bit NVIDIA libraries"
reset; "$script" 2>/dev/null; [ ! -s "$MOCK_CALLS" ] || fail "32-bit signature stored for Epic: $(cat "$MOCK_CALLS")"

# --- the NVIDIA GPU is powered off (oculus-gpu-mode intel): no NVIDIA work, the signature just changes ---
rm -rf "$work/pci/0000:00:04.0"
reset; "$script" 2>/dev/null || fail "NVIDIA removed run"
[ -z "$(calls)" ] || fail "nothing to install without the NVIDIA GPU: $(calls)"
reset; "$script" 2>/dev/null; [ ! -s "$MOCK_CALLS" ] || fail "the new signature is stored, so no further work: $(cat "$MOCK_CALLS")"

# --- failures are retried; an unpublished extension is a failure ---
printf 'ext.three\n' >> "$OCULUS_EXTENSIONS_LIST"
reset; if "$script" 2>/dev/null; then fail "an extension missing from the remote must exit non-zero"; fi
printf 'ext.three\tf45\n' >> "$MOCK_PUBLISHED"; export MOCK_FAIL=ext.three
reset; if "$script" 2>/dev/null; then fail "a failed install must exit non-zero"; fi
export MOCK_FAIL=""; reset
"$script" 2>/dev/null || fail "retry should succeed"
[ "$(calls)" = "ext.three//f45 " ] || fail "the failed extension is retried alone: $(calls)"
export MOCK_OFFLINE=1; printf 'ext.four\n' >> "$OCULUS_EXTENSIONS_LIST"; reset
if "$script" 2>/dev/null; then fail "offline must exit non-zero so systemd retries"; fi
echo "ok"
