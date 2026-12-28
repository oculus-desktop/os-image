# syntax=docker/dockerfile:1
# Oculus Desktop: Pantheon on fedora-bootc.
ARG FEDORA_VERSION=45
ARG PANTHEON_REPO_IMAGE=ghcr.io/oculus-desktop/pantheon-repo:latest
# 1: the RPMs and repodata must be signed with the packages key (ADR 0034). 0 only for a local test with an unsigned repo.
ARG PANTHEON_REPO_GPGCHECK=1
# NVIDIA_AKMODS: Universal Blue's prebuilt, ublue-signed NVIDIA kernel modules and matching userspace RPMs
# (ghcr.io/ublue-os/akmods-nvidia-open). Easy Anti-Cheat accepts their signing key. The kernel and driver version
# come from this image: the modules are built for exactly one stock Fedora kernel, and the image is pinned to it.
# CI passes the image by digest (nvidia/ci-select.sh); the default tracks the newest ublue build for this Fedora.
ARG NVIDIA_AKMODS=ghcr.io/ublue-os/akmods-nvidia-open:main-${FEDORA_VERSION}
# KERNEL_VERSION (optional) asserts the image kernel (the /usr/lib/modules name, e.g. 7.3.8-300.fc45.x86_64); it
# must equal the kernel the akmods were built for, which is what the image uses when this is empty.
ARG KERNEL_VERSION=
# UBLUE_AKMODS: Universal Blue's prebuilt gaming hardware modules (drivers/install.sh), for the same kernel as
# NVIDIA_AKMODS. CI passes it by digest.
ARG UBLUE_AKMODS=ghcr.io/ublue-os/akmods:main-${FEDORA_VERSION}
# NVIDIA_VERSION (optional) asserts the driver version of the akmods (CI sets it for the image labels).
ARG NVIDIA_VERSION=
# FEDORA_TIER: where tier 1 (Fedora, RPM Fusion, NVIDIA userspace and modules) comes from. The default builds it here
# (stage fedora-tier); CI passes a published image so unchanged Fedora layers are reused (ci/ensure-tier.sh).
ARG FEDORA_TIER=fedora-tier
FROM ${PANTHEON_REPO_IMAGE} AS pantheon-repo

# ---------------------------------------------------------------------------
# 0. Universal Blue akmods (prebuilt NVIDIA kmod + userspace RPMs), then a base with exactly one, pinned kernel:
#    the one the kmod was built for. Shared by every later stage so they always see the same kernel.
# ---------------------------------------------------------------------------
FROM ${NVIDIA_AKMODS} AS nvidia-out
FROM ${UBLUE_AKMODS} AS drivers-out

FROM quay.io/fedora/fedora-bootc:${FEDORA_VERSION} AS base
ARG KERNEL_VERSION
RUN --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=nvidia-out,source=/rpms,target=/nvidia-out \
    /nvidia/pin-kernel.sh /nvidia-out "${KERNEL_VERSION}"

# What the Oculus RPMs pull in from Fedora: install them in a throwaway stage and record the packages that were not
# already there. The Fedora packages tier 1 lists explicitly are installed here too, so dnf makes the same dependency
# choices as in tier 1 (e.g. tuned-ppd, not power-profiles-daemon, for ppd-service). Tier 1 installs that list, so the final image's `dnf install oculus-*` only has Oculus RPMs left to
# fetch (libghostty-* and git-credential-manager are Oculus-built too, so they are filtered out like oculus-*, and so are the Myna speech packages Fedora does not ship). Only the package NAMES leave this stage, so Oculus RPM changes do not invalidate tier 1.
FROM base AS closure-probe
ARG PANTHEON_REPO_GPGCHECK
RUN --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && rpm -qa --qf '%{NAME}\n' | sort -u > /before.txt \
    && dnf -y install \
      tuned-ppd plymouth plymouth-plugin-two-step plymouth-scripts gnome-session gnome-settings-daemon \
      xdg-user-dirs xdg-user-dirs-gtk nm-connection-editor \
      oculus-gala oculus-wingpanel oculus-dock oculus-greeter oculus-session-settings \
      oculus-settings-daemon oculus-settings oculus-applications-menu oculus-files oculus-terminal \
      oculus-stylesheet oculus-icons oculus-sound-theme oculus-wallpapers oculus-default-settings \
      oculus-pantheon-agent-polkit oculus-portals oculus-notifications oculus-quick-settings \
      oculus-onboarding oculus-initial-setup oculus-pantheon-wayland oculus-granite7 oculus-marble7 oculus-models oculus-agent oculus-settings-ai oculus-panel-models oculus-panel-agents oculus-panel-bluetooth \
      oculus-panel-datetime oculus-panel-dictation oculus-panel-keyboard oculus-panel-network oculus-panel-nightlight \
      oculus-panel-notifications oculus-panel-omarchy oculus-panel-power oculus-panel-sni oculus-panel-sound \
      oculus-settings-desktop oculus-settings-display oculus-settings-network oculus-settings-sound \
      oculus-settings-system oculus-settings-useraccounts oculus-settings-power oculus-settings-keyboard \
      oculus-settings-applications oculus-settings-bluetooth oculus-settings-mouse-touchpad \
      oculus-settings-security-privacy oculus-settings-locale oculus-settings-datetime \
      oculus-bluetooth-daemon oculus-appcenter oculus-settings-screentime-limits oculus-sideload \
      oculus-settings-notifications oculus-online-accounts oculus-online-accounts-libs oculus-settings-onlineaccounts oculus-settings-printers oculus-tailscale \
      oculus-settings-sharing oculus-settings-wacom oculus-settings-gamepad oculus-settings-vr oculus-settings-disks oculus-lighting oculus-android oculus-audio-network oculus-settings-lighting oculus-devices oculus-devices-libs openrgb oculus-monitor oculus-contractor oculus-activity oculus-family oculus-pairing oculus-settings-pairing oculus-app-services oculus-fontsd \
      oculus-shortcut-overlay oculus-feedback git-credential-manager oculus-keyring oculus-home-migrate oculus-debuginfod oculus-afterimage oculus-release oculus-backgrounds oculus-plymouth-theme \
      myna myna-server myna-server-whisper myna-server-openvino llama-cpp llama-cpp-cuda \
      stable-diffusion-cpp stable-diffusion-cpp-cuda acestep-cpp acestep-cpp-cuda \
    ; rc=$?; rm -f /etc/yum.repos.d/oculus-pantheon.repo; [ $rc -eq 0 ] || exit $rc \
    && rpm -qa --qf '%{NAME}\n' | sort -u > /after.txt \
    && comm -13 /before.txt /after.txt | grep -vE '^(oculus-|libghostty-|git-credential-manager$|gpg-pubkey|myna|llama-cpp|stable-diffusion-cpp|acestep-cpp|cuda-cudart|libcublas|ctranslate2|python3-(ctranslate2|faster-whisper|av|openvino-genai)$|openvino-(genai|tokenizers))' > /closure.txt \
    && test -s /closure.txt

# ---------------------------------------------------------------------------
# TIER 1 (fedora-tier): everything that comes from Fedora, RPM Fusion or NVIDIA, and nothing Oculus-built except
# the signed NVIDIA modules. Published as ghcr.io/oculus-desktop/os-image-base by CI and only rebuilt when its
# inputs change (ci/ensure-tier.sh), so an Oculus-only change reuses these layers byte for byte. Keep Oculus RPMs,
# overlays and config OUT of this tier.
# ---------------------------------------------------------------------------
FROM base AS fedora-tier
ARG PANTHEON_REPO_GPGCHECK
LABEL org.opencontainers.image.source="https://github.com/oculus-desktop/os-image"

# The base image lags Fedora's updates, and `dnf install` only upgrades what it needs: upgrade the rest, or
# ci/ensure-tier.sh finds the same pending update after every rebuild. Every package built from the kernel source RPM stays pinned (nvidia/pin-kernel.sh).
RUN dnf -y upgrade --exclude='kernel*' --exclude=python3-perf && dnf clean all

# ---------------------------------------------------------------------------
# 1. Codecs: Fedora's free set + Cisco OpenH264 + GStreamer (for Epiphany playback)
# ---------------------------------------------------------------------------
# Only what Fedora may ship. The patent-encumbered rest (H.264/H.265 software codecs from RPM Fusion) is the opt-in
# "Extra Codecs" app in Oculus Software (flatpak-remote/extra-codecs); nothing from RPM Fusion is in the image.
RUN dnf -y install --enable-repo=fedora-cisco-openh264 \
      gstreamer1-plugins-base gstreamer1-plugins-good gstreamer1-plugins-bad-free \
      gstreamer1-plugins-ugly-free gstreamer1-plugin-libav \
      openh264 gstreamer1-plugin-openh264 mozilla-openh264 \
    && dnf clean all

# Dependencies of the Oculus RPMs (resolved by closure-probe) plus the Fedora packages the desktop needs directly.
RUN --mount=type=bind,from=closure-probe,source=/closure.txt,target=/closure.txt \
    dnf -y install \
      tuned-ppd plymouth plymouth-plugin-two-step plymouth-scripts gnome-session gnome-settings-daemon \
      xdg-user-dirs xdg-user-dirs-gtk nm-connection-editor \
      $(cat /closure.txt) \
    && dnf clean all

# ---------------------------------------------------------------------------
# 3. System tools
# ---------------------------------------------------------------------------
# firewalld, chrony, upower, tuned-ppd, accountsservice and iio-sensor-proxy back the
# Language & Region, Date & Time, Power and Security & Privacy panels. tuned-ppd provides `ppd-service`
# (it replaces power-profiles-daemon and keeps the net.hadess.PowerProfiles D-Bus API); gamemode lets
# games request the Performance profile (see ADR 0007); localsearch is the file index behind Slingshot file search and bc powers its calculator. /usr is read-only at runtime,
# so every locale a user may pick must be baked in here (see docs: Locales).
RUN dnf -y install \
      firewalld chrony upower tuned tuned-ppd gamemode steam-devices bsdtar localsearch bc accountsservice iio-sensor-proxy \
      glibc-langpack-en glibc-langpack-de glibc-langpack-fr glibc-langpack-es glibc-langpack-it \
      glibc-langpack-pt glibc-langpack-nl glibc-langpack-pl glibc-langpack-ru glibc-langpack-uk \
      glibc-langpack-tr glibc-langpack-sv glibc-langpack-ja glibc-langpack-ko glibc-langpack-zh \
      glibc-langpack-ar glibc-langpack-he glibc-langpack-hi \
    && dnf clean all

# Backends for the Printers, Sharing, Online Accounts and Wacom panels (runtime Requires of the plugs too).
# Printers: cups + cups-pk-helper (polkit-gated changes). Sharing: per-user rygel (DLNA). Online Accounts:
# evolution-data-server sources plus Fedora's gnome-online-accounts, which tier 2 replaces with our fork.
# evolution-ews-core lets those EDS daemons serve Exchange and Microsoft 365 calendars and contacts.
# gvfs-goa mounts GOA Files (OneDrive) in Files and the file chooser. Remote Desktop: gnome-remote-desktop, replaced by
# the Oculus rebuild in tier 2 and off until the user turns it on in Sharing.
RUN dnf -y install \
      cups cups-pk-helper rygel evolution-data-server evolution-ews-core gnome-online-accounts gnome-online-accounts-gtk gvfs-goa libwacom \
      gnome-remote-desktop \
    && dnf clean all

# Wi-Fi, mobile broadband and VPN backends for the Network panel; bluez for Bluetooth; user folders (Music, Videos,
# Pictures) for Files and the Sharing panel; fallback fonts so emoji and CJK text render; and the screen reader stack
# (Orca, speech-dispatcher, brltty for braille) that elementary OS ships by default.
RUN dnf -y install \
      NetworkManager-wifi NetworkManager-wwan NetworkManager-pptp-gnome wpa_supplicant iw wireguard-tools \
      linux-firmware iwlwifi-mvm-firmware iwlwifi-mld-firmware iwlwifi-dvm-firmware iwlbluetooth-firmware \
      realtek-firmware mt7xxx-firmware atheros-firmware brcmfmac-firmware \
      bluez xdg-utils alsa-utils zip \
      google-noto-sans-fonts google-noto-sans-cjk-fonts google-noto-color-emoji-fonts \
      orca speech-dispatcher brltty \
    && dnf clean all

# Input methods for Chinese, Japanese, Korean, Vietnamese and others (Keyboard panel -> Input Method), HP and common
# non-driverless printer drivers (the Printers panel uses cups + cups-pk-helper), VM integration (SPICE clipboard and
# resize), FUSE-backed GVfs mounts for Files, and htop, matching what elementary OS ships.
RUN dnf -y install \
      ibus-hangul ibus-libpinyin ibus-m17n ibus-table ibus-table-chinese ibus-table-chinese-cangjie \
      ibus-table-chinese-quick ibus-table-chinese-wubi-jidian ibus-mozc ibus-anthy ibus-chewing ibus-unikey \
      hplip foomatic-db-ppds foo2zjs printer-driver-brlaser splix c2esp pnm2ppa ptouch-driver \
      spice-vdagent gvfs-fuse htop \
    && dnf clean all

RUN dnf -y install \
      rsms-inter-fonts tumbler jq libnotify flatpak dbus-daemon fwupd greetd greetd-selinux kmscon malcontent malcontent-pam pam_oo7 oo7-daemon oo7-portal oo7-cli tpm2-tss stratisd stratis-cli podman toolbox zram-generator-defaults \
    && dnf clean all

# Virtual machines: QEMU with KVM, UEFI firmware (edk2-ovmf) and virtiofsd for shared folders. bubblewrap comes with flatpak.
# qemu-system-x86 (not -core) brings the display (GTK/SDL, virtio-gpu, OpenGL), audio (PipeWire), USB redirect and block
# modules a desktop VM needs; qemu-img creates disks; swtpm is the software TPM (Windows 11); passt is user-mode networking;
# qemu-system-aarch64-core + edk2-aarch64 run arm64 VMs; qemu-user-static-aarch64 registers binfmt handlers so podman can
# run and build arm64 containers. /dev/kvm is world-accessible (Fedora's default udev rule). `oculus-vm` wraps all of it.
# rootfs/etc/modules-load.d/ loads vhost_vsock and vhost_net (guest networking and vsock offload).
# qemu-ui-dbus is the D-Bus display (-display dbus) that Oculus Machines embeds with Libmks; qemu-system-x86 does not pull it in.
RUN dnf -y install qemu-system-x86 qemu-ui-dbus qemu-img edk2-ovmf virtiofsd swtpm swtpm-tools passt \
      qemu-system-aarch64-core edk2-aarch64 qemu-user-static-aarch64 \
    && dnf clean all

# Developer tooling (see docs/adr/0010-developer-platform.md). git + helpers: git-credential-oo7 is the Secret Service
# credential helper (Git Credential Manager, for Azure Repos, comes with the Oculus RPMs below),
# delta/difftastic are the pager and structural diff (rootfs/etc/gitconfig). gcr provides
# gcr-ssh-agent (SSH_AUTH_SOCK, passphrases kept in the oo7 keyring). mkcert + nss-tools back the local HTTPS CA
# (oculus-mkcert-ca.service); podman-docker/podman-compose give the docker CLI and compose on rootless podman
# (user podman.socket + DOCKER_HOST exported by oculus-session-env.service). The rest are everyday CLI tools (fastfetch's Oculus branding comes from oculus-release), FIDO/smartcard
# support for hardware SSH keys, and adb. mise itself comes from its COPR in the Oculus layer below. elfutils has eu-stack,
# with which Feedback names the functions and lines of a crash from the debug symbol servers.
RUN dnf -y install \
      git git-lfs gh git-delta difftastic git-credential-oo7 openssh-clients gcr libsecret \
      mkcert nss-tools podman-docker podman-compose \
      ripgrep fd-find bat eza fzf zoxide tmux direnv yq btop just fastfetch \
      libfido2 pcsc-lite pcsc-lite-ccid yubikey-manager android-tools \
      awscli2 azure-cli elfutils \
    && dnf clean all

# ---------------------------------------------------------------------------
# 3b. NVIDIA graphics: Universal Blue's signed open kernel modules plus the matching userspace driver stack from
#     the same akmods image (no NVIDIA or negativo17 repo needed; the SELinux policy comes from our own repo). On machines without an NVIDIA GPU nothing
#     loads these modules (they autoload by PCI alias only).
# ---------------------------------------------------------------------------
RUN --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=nvidia-out,source=/rpms,target=/nvidia-out \
    --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && /nvidia/install-userspace.sh /nvidia-out

# ---------------------------------------------------------------------------
# 3c. Gaming hardware modules (Xbox pads and wireless adapter, Razer keyboards and mice, virtual camera), prebuilt
#     and signed by Universal Blue. Like NVIDIA's, they load only for matching hardware (v4l2loopback at boot).
# ---------------------------------------------------------------------------
RUN --mount=type=bind,source=drivers,target=/drivers \
    --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=drivers-out,source=/rpms,target=/drivers-out \
    /drivers/install.sh /drivers-out

# switcheroo-control lets the compositor and apps pick the right GPU on hybrid (Optimus/PRIME) laptops.
RUN dnf -y install switcheroo-control mokutil && dnf clean all

# Fedora packages that other packages pulled in (python3-perf, kernel-tools, ...) come from the kernel source RPM too:
# move them to the image kernel's build, so the image never mixes kernel versions.
RUN --mount=type=bind,source=nvidia,target=/nvidia /nvidia/sync-kernel-pkgs.sh

# ---------------------------------------------------------------------------
# TIER 2 (final image): the Oculus layers on top of tier 1. CI passes the published tier 1 as FEDORA_TIER; building
# without it builds tier 1 here first.
# ---------------------------------------------------------------------------
FROM ${FEDORA_TIER}
ARG PANTHEON_REPO_GPGCHECK

ARG KERNEL_VERSION
ARG NVIDIA_VERSION
LABEL org.opencontainers.image.title="Oculus Desktop" \
      org.opencontainers.image.source="https://github.com/oculus-desktop/os-image" \
      org.oculus.kernel.version="${KERNEL_VERSION}" \
      org.oculus.nvidia.version="${NVIDIA_VERSION}" \
      containers.bootc="1"

# ---------------------------------------------------------------------------
# 2. Pantheon desktop (built from oculus-desktop/oculus-* forks, see oculus-desktop/packages)
# ---------------------------------------------------------------------------
# Fedora does not ship Pantheon. The RPMs are built in oculus-desktop/packages and published
# to GHCR as an OCI image holding a dnf repo; it is bind-mounted here, so no repo file stays in
# the final image. Local test: --build-arg PANTHEON_REPO_IMAGE=localhost/pantheon-repo
# Their Fedora dependencies are already in tier 1, so this only installs Oculus RPMs.
RUN --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && dnf -y install \
      oculus-gala oculus-wingpanel oculus-dock oculus-greeter oculus-session-settings \
      oculus-settings-daemon oculus-settings oculus-applications-menu oculus-files oculus-terminal \
      oculus-stylesheet oculus-icons oculus-sound-theme oculus-wallpapers oculus-default-settings \
      oculus-pantheon-agent-polkit oculus-portals oculus-notifications oculus-quick-settings \
      oculus-onboarding oculus-initial-setup oculus-pantheon-wayland oculus-granite7 oculus-marble7 oculus-models oculus-agent oculus-settings-ai oculus-panel-models oculus-panel-agents oculus-panel-bluetooth \
      oculus-panel-datetime oculus-panel-dictation oculus-panel-keyboard oculus-panel-network oculus-panel-nightlight \
      oculus-panel-notifications oculus-panel-omarchy oculus-panel-power oculus-panel-sni oculus-panel-sound \
      oculus-settings-desktop oculus-settings-display oculus-settings-network oculus-settings-sound \
      oculus-settings-system oculus-settings-useraccounts oculus-settings-power oculus-settings-keyboard \
      oculus-settings-applications oculus-settings-bluetooth oculus-settings-mouse-touchpad \
      oculus-settings-security-privacy oculus-settings-locale oculus-settings-datetime \
      oculus-bluetooth-daemon oculus-appcenter oculus-settings-screentime-limits oculus-sideload \
      oculus-settings-notifications oculus-online-accounts oculus-online-accounts-libs oculus-settings-onlineaccounts oculus-settings-printers oculus-tailscale \
      oculus-settings-sharing oculus-settings-wacom oculus-settings-gamepad oculus-settings-vr oculus-settings-disks oculus-lighting oculus-android oculus-audio-network oculus-settings-lighting oculus-devices oculus-devices-libs openrgb oculus-monitor oculus-contractor oculus-activity oculus-family oculus-pairing oculus-settings-pairing oculus-app-services oculus-fontsd \
      oculus-shortcut-overlay oculus-feedback git-credential-manager oculus-keyring oculus-home-migrate oculus-debuginfod oculus-afterimage oculus-release oculus-backgrounds oculus-plymouth-theme \
      myna myna-server myna-server-whisper myna-server-openvino llama-cpp llama-cpp-cuda \
      stable-diffusion-cpp stable-diffusion-cpp-cuda acestep-cpp acestep-cpp-cuda \
    && dnf -y upgrade 'gvfs*' 'gnome-settings-daemon*' 'mutter*' gnome-remote-desktop 'malcontent*' 'accountsservice*' 'flatpak*' xdg-desktop-portal xdg-dbus-proxy 'glib2*' 'gstreamer1-plugins-base*' 'waydroid*' desktop-file-utils \
      'openvino*' 'libopenvino*' 'python3-openvino*' 'intel-npu-*' 'plymouth*' 'libportal*' \
    && rpm -q oculus-online-accounts oculus-online-accounts-libs \
    && rpm -q --qf '%{RELEASE}' gnome-remote-desktop | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' malcontent-libs | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' libportal | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' accountsservice | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' flatpak | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' xdg-dbus-proxy | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' xdg-desktop-portal | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' waydroid | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' glib2 | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' gstreamer1-plugins-base | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' desktop-file-utils | grep -q '\.oculus' \
    && rpm -q --qf '%{RELEASE}' plymouth-plugin-two-step | grep -q '\.oculus' \
    && /ci/check-rebuilds.sh oculus-pantheon \
    ; rc=$?; rm -f /etc/yum.repos.d/oculus-pantheon.repo; dnf clean all; exit $rc
# oculus-online-accounts is our fork of GNOME Online Accounts (Oculus Desktop accounts, and Google Drive): installing it
# replaces Fedora's packages from tier 1, which it obsoletes.
# The upgrade takes Oculus rebuilds of Fedora packages (packages/specs/oculus-gvfs: Google Drive in Files and the file
# chooser) from the same repo. They are already installed from Fedora in tier 1, so `install`
# alone would do nothing; their higher release (4.oculus1) wins the upgrade. gnome-settings-daemon (1.oculus1) is the
# same: it lets the lid close action apply with an external monitor (packages/specs/oculus-gnome-settings-daemon).
# glib2 is Fedora Rawhide's, rebuilt (packages/specs/oculus-glib2): the XDG Intents support that picks the default
# terminal is newer than this Fedora. desktop-file-utils is Rawhide's too: only 0.29 writes the intent.cache that lets
# Settings list every terminal, not just the default one. gnome-remote-desktop must never ship as Fedora's build: only ours makes Gala lock the screen for an RDP client, so the
# build fails if the repo does not have it yet. Waydroid comes in as a dependency of oculus-android and must be our build too:
# only ours applies parental controls to Android apps. The same goes for malcontent (only ours blocks a listed site's
# subdomains) and flatpak (only ours puts the website filter into every sandbox).
# accountsservice is ours too (packages/specs/oculus-accountsservice): only ours lists systemd-homed users on a system with many
# accounts and saves their screen time limits without hitting systemd-homed's rate limit. It follows Fedora's updates by itself.
# xdg-desktop-portal is Fedora's with the experimental Credential portal (packages/specs/oculus-xdg-desktop-portal), which
# passkeys go through; the drop-in in rootfs/usr/lib/systemd/user/xdg-desktop-portal.service.d turns it on.
# plymouth is Fedora's with one change (packages/specs/oculus-plymouth): the maker's logo keeps its size on a desktop.
# gstreamer1-plugins-base is Fedora's with one patch: its GL colour conversion crashed the NVIDIA driver.
# libportal is Fedora's with one patch: an app that destroys its window from a portal request's callback crashed.
# ci/check-rebuilds.sh fails the build once Fedora has a newer version than any of our rebuilds, until packages catches up.

# mise (polyglot toolchain manager, https://mise.jdx.dev) from its COPR. Installed here, not in tier 1, so the Fedora tier
# stays Fedora-only. The Oculus layers are rebuilt on every CI run (daily schedule, no build cache), so each build takes
# the newest COPR build. The repo file is removed in the same RUN, like the Pantheon repo above.
RUN printf '[copr-jdxcode-mise]\nname=mise (COPR jdxcode/mise, build-time)\nbaseurl=https://download.copr.fedorainfracloud.org/results/jdxcode/mise/fedora-$releasever-$basearch/\ngpgcheck=1\ngpgkey=https://download.copr.fedorainfracloud.org/results/jdxcode/mise/pubkey.gpg\nenabled=1\nskip_if_unavailable=0\n' > /etc/yum.repos.d/copr-jdxcode-mise.repo \
    && dnf -y install mise \
    ; rc=$?; rm -f /etc/yum.repos.d/copr-jdxcode-mise.repo; dnf clean all; exit $rc

# Tailscale (https://tailscale.com) from its official repo, same pattern as mise: installed in tier 2 so tier 1 stays Fedora-only,
# and the repo file is removed in the same RUN. The unit stays disabled: Settings > Network and onboarding turn it on
# (oculus-tailscale helper), so a machine that never opts in runs no Tailscale daemon.
RUN printf '[tailscale-stable]\nname=Tailscale stable (build-time)\nbaseurl=https://pkgs.tailscale.com/stable/fedora/$basearch\nenabled=1\ntype=rpm\nrepo_gpgcheck=1\ngpgcheck=1\ngpgkey=https://pkgs.tailscale.com/stable/fedora/repo.gpg\nskip_if_unavailable=0\n' > /etc/yum.repos.d/tailscale.repo \
    && dnf -y install tailscale \
    ; rc=$?; rm -f /etc/yum.repos.d/tailscale.repo; dnf clean all; exit $rc

# session-manager-plugin (the AWS Systems Manager Session Manager plugin): `aws ssm start-session` needs it, and Sequeler's AWS SSM tunnels run through it
# (oculus-settings-daemon's tunnel bridge, docs/adr/0017-tunnel-bridge.md). Not in Fedora and AWS publishes no repo, so it is AWS's
# own RPM at a pinned version and checksum: a new release is a change here (the build fails on a mismatch rather than installing
# whatever the "latest" link serves). Installed in tier 2 so tier 1 stays Fedora-only. x86_64 only, like the rest of the image.
ARG SSM_PLUGIN_VERSION=1.2.896.0
ARG SSM_PLUGIN_SHA256=89a4a07fcb92169bdd2f07c2531acd11b84857338172e7638964aaa08fd5f0e3
RUN test "$(uname -m)" = x86_64 \
    && curl -fsSL -o /tmp/session-manager-plugin.rpm "https://s3.amazonaws.com/session-manager-downloads/plugin/${SSM_PLUGIN_VERSION}/linux_64bit/session-manager-plugin.rpm" \
    && echo "${SSM_PLUGIN_SHA256}  /tmp/session-manager-plugin.rpm" | sha256sum -c - \
    && dnf -y install /tmp/session-manager-plugin.rpm \
    ; rc=$?; rm -f /tmp/session-manager-plugin.rpm; dnf clean all; exit $rc

# Oculus is a Pantheon-only desktop: no GNOME session entries and no gnome-shell/gdm (oculus-session-settings
# no longer requires gnome-session-wayland-session). Keep the guard so a future dependency cannot bring one back.
RUN ! ls /usr/share/wayland-sessions/ /usr/share/xsessions/ 2>/dev/null | grep -q '^gnome' \
    && test -e /usr/share/wayland-sessions/pantheon-wayland.desktop \
    && test -z "$(rpm -qa gnome-shell gdm gnome-tour)"

# ---------------------------------------------------------------------------
# 4. System overlays (systemd presets, modules-load, dconf defaults, the Oculus Flatpak remote)
# ---------------------------------------------------------------------------
# malcontent web filtering needs `malcontent` in nsswitch hosts (authselect custom profile, see docs/system-integration.md in malcontent).
# Group merging: a systemd-homed account's groups are in its own record, so without it `wheel` has no members as far as
# getgrnam() can tell, and accountsservice calls every homed administrator a standard user.
# mDNS: without with-mdns4 no `.local` name resolves, so network printers are found but cannot be added.
# Overlays go in /etc (bootc lint rejects /usr/etc inside container images).
COPY rootfs/ /
RUN mkdir -p /etc/dconf/profile \
    && printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user \
    && dconf update \
    && chmod 600 /usr/lib/NetworkManager/system-connections/*.nmconnection \
    && semodule -n -i /usr/share/oculus/selinux/oculus-keyring.cil \
    && semodule -n -i /usr/share/oculus/selinux/oculus-home.cil \
    && semodule -n -i /usr/share/oculus/selinux/oculus-android.cil \
    && semodule -n -i /usr/share/oculus/selinux/oculus-action.cil \
    && semodule -n -i /usr/share/oculus/selinux/oculus-afterimage.cil \
    && semodule -n -i /usr/share/oculus/selinux/oculus-coredump.cil \
    && authselect create-profile oculus -b local --symlink-meta --symlink-pam \
    && sed -i 's/^hosts:.*/hosts:      files myhostname malcontent {if "with-mdns4":mdns4_minimal [NOTFOUND=return]} resolve [!UNAVAIL=return] dns/' /etc/authselect/custom/oculus/nsswitch.conf \
    && authselect select custom/oculus with-silent-lastlog with-systemd-homed with-group-merging with-mdns4 --force \
    && for stack in system-auth password-auth; do \
         cp --remove-destination "$(readlink -f /etc/authselect/custom/oculus/$stack)" /etc/authselect/custom/oculus/$stack \
         && sed -i '0,/^account/s//account     requisite                    pam_oculus_home_migrate.so\n&/' /etc/authselect/custom/oculus/$stack; done \
    && authselect apply-changes \
    && grep -q pam_oculus_home_migrate /etc/pam.d/system-auth && grep -q pam_oculus_home_migrate /etc/pam.d/password-auth \
    && grep -q '^group:.*\[SUCCESS=merge\].*systemd' /etc/authselect/nsswitch.conf \
    && grep -q '^hosts:.*mdns4_minimal \[NOTFOUND=return\]' /etc/authselect/nsswitch.conf \
    && ln -sf firewalld-workstation.conf /etc/firewalld/firewalld.conf \
    && systemctl preset-all --preset-mode=enable-only \
    && systemctl --global preset-all --preset-mode=enable-only \
    && systemctl mask flatpak-add-fedora-repos.service \
    && systemctl disable waydroid-container.service \
    && test -x /usr/libexec/oculus-home-grow && command -v pgrep btrfs \
    && systemctl cat systemd-homed-activate.service | grep -qx 'TimeoutStopSec=15min'

# Fedora's install counter (rpm-ostree-countme): repo files with the Fedora release in the metalink URLs, seen only by
# that unit (rpm-ostree-countme.service.d/10-oculus.conf). Fails the build if Fedora's repo files change shape.
RUN fedora="$(. /usr/lib/os-release && echo "$BASE_VERSION_ID")" && test -n "$fedora" \
    && mkdir -p /usr/lib/oculus/countme-repos \
    && cp /usr/share/dnf5/repos.d/*.repo /usr/lib/oculus/countme-repos/ \
    && sed -i "/^metalink=/s/\$releasever/$fedora/g" /usr/lib/oculus/countme-repos/*.repo \
    && grep -qx "metalink=.*repo=fedora-$fedora&arch=.*" /usr/lib/oculus/countme-repos/fedora.repo \
    && grep -qx "metalink=.*repo=updates-released-f$fedora&arch=.*" /usr/lib/oculus/countme-repos/fedora-updates.repo \
    && grep -qx 'countme=1' /usr/lib/oculus/countme-repos/fedora.repo \
    && grep -qx 'countme=1' /usr/lib/oculus/countme-repos/fedora-updates.repo

# The only preinstalled Flatpak remote is Oculus Apps (/etc/flatpak/remotes.d/oculus.flatpakrepo). The browser and the
# other default apps are downloaded from it on first boot (oculus-flatpak-preinstall). Fedora and Flathub definitions are
# in /usr/share/oculus/remotes/ and are only added when the user switches them on in Software.
# Apps shipped in this image as RPMs must not show up again from those optional remotes, so list their IDs in a filter.
RUN mkdir -p /usr/share/oculus/filters \
    && { echo '# Generated at image build time: apps this image ships as RPMs (from their AppStream metainfo)'; \
         cat /usr/share/metainfo/*.xml /usr/share/appdata/*.xml 2>/dev/null | grep -o '<id[^>]*>[^<]*</id>' \
           | sed -E 's#</?id[^>]*>##g; s#\.desktop$##' | sort -u | sed 's/^/deny /'; } \
       > /usr/share/oculus/filters/in-image-apps.filter

# Firewall: Fedora Workstation's own firewalld setup (zone FedoraWorkstation: dhcpv6-client, ssh, samba-client and
# every port >= 1025, so the user's own apps work and unsolicited traffic to system ports is rejected).
# firewalld's %post only selects it when os-release says VARIANT_ID=workstation, which Oculus does not, so
# link firewalld-workstation.conf like Fedora does (above). Fail the build if the default ever drifts.
# SSH is not in that zone here (/etc/firewalld/zones/FedoraWorkstation.xml): it is answered on the tailnet only, through
# the tailscale zone, and the Firewall page can open it for other networks.
RUN test "$(readlink /etc/firewalld/firewalld.conf)" = firewalld-workstation.conf \
    && test "$(firewall-offline-cmd --get-default-zone)" = FedoraWorkstation \
    && firewall-offline-cmd --check-config \
    && ! firewall-offline-cmd --zone=FedoraWorkstation --list-services | grep -qw ssh \
    && firewall-offline-cmd --zone=tailscale --list-services | grep -qw ssh \
    && systemctl is-enabled firewalld.service

# ---------------------------------------------------------------------------
# 5. Initramfs: bake the oculus Plymouth theme (Theme=oculus in /etc/plymouth/plymouthd.conf) into the bootc initrd
# ---------------------------------------------------------------------------
# The installer can encrypt the root with a key only the TPM holds, so the initramfs must be able to unlock that.
# bootc keeps the initramfs next to the kernel in /usr/lib/modules; the base image's dracut config already
# sets hostonly=no and the ostree/bootc modules. Fail the build if the theme did not make it in.
# --reproducible + SOURCE_DATE_EPOCH make the initramfs byte-identical for identical inputs, so a build that did not
# touch anything the initramfs contains does not re-ship it (it is ~350 MB). The build also runs with
# `podman build --timestamp`, which clamps every layer's file times so layer digests depend on content only.
ARG SOURCE_DATE_EPOCH=1
RUN kver="$(cd /usr/lib/modules && echo *)" \
    && dracut --reproducible --force --kver "$kver" "/usr/lib/modules/$kver/initramfs.img" \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -q 'usr/share/plymouth/themes/oculus/oculus.plymouth' \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -q 'Plymouth.ttf -> /usr/share/fonts/rsms-inter-fonts/Inter-Regular.ttf' \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -q 'usr/share/plymouth/themes/oculus/watermark.png' \
    && grep -q '^UseSimpledrm=0' /etc/plymouth/plymouthd.conf \
    && grep -q '^Theme=oculus' /etc/plymouth/plymouthd.conf \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -q 'usr/bin/systemd-cryptsetup$' \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -q 'cryptsetup/libcryptsetup-token-systemd-tpm2\.so$'

# ---------------------------------------------------------------------------
# 6. Final validation
# ---------------------------------------------------------------------------
# Every default Oculus component must come from its oculus-* fork, and no upstream Pantheon package may have
# slipped in as a dependency. The list is shipped in the image so tests can use it too.
RUN missing="$(grep -vE '^\s*(#|$)' /usr/share/oculus/required-packages.txt | while read -r p; do rpm -q --quiet "$p" || echo "$p"; done)" \
    && if [ -n "$missing" ]; then echo "missing required Oculus packages: $missing" >&2; exit 1; fi \
    && foreign="$(rpm -qa --qf '%{NAME}\n' | grep -E '^(pantheon-|elementary-|switchboard|wingpanel|gala$|sideload$|plank|xdg-desktop-portal-pantheon)' || true)" \
    && if [ -n "$foreign" ]; then echo "non-Oculus Pantheon packages installed: $foreign" >&2; exit 1; fi \
    && devel="$(rpm -qa --qf '%{NAME}\n' | grep -- '-devel$' || true)" \
    && if [ -n "$devel" ]; then echo "development packages installed (a runtime package probably ships a .pc file): $devel" >&2; exit 1; fi

# Everything compiled comes from a package: a package has its debuginfo published (oculus-debuginfod), so a crash in
# anything Oculus builds can be debugged. Something compiled into the image by hand would have none.
RUN --mount=type=bind,source=ci,target=/ci /ci/check-compiled-packaged.sh

# The skills coding agents are given about this system must not name a command, setting or file it does not have
RUN --mount=type=bind,source=ci,target=/ci /ci/check-agent-skills.sh

# NVIDIA: the modules must exist for the image kernel, match the userspace version and be signed by Universal Blue.
RUN kver="$(cd /usr/lib/modules && echo *)" \
    && nv="$(cat /usr/share/oculus/nvidia-version)" \
    && test "$(modinfo -k "$kver" -F version nvidia)" = "$nv" \
    && { [ -z "${NVIDIA_VERSION}" ] || test "$nv" = "${NVIDIA_VERSION}"; } \
    && { [ -z "${KERNEL_VERSION}" ] || test "$kver" = "${KERNEL_VERSION}"; } \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -Eq 'nvidia-drm\.ko' \
    && modinfo -k "$kver" -F signer nvidia | grep -qx 'ublue kernel' \
    && rpm -q nvidia-driver libcublas >/dev/null

# Every package built from the kernel source RPM (kernel-tools, python3-perf, ...) must be on the image kernel's
# version (sync-kernel-pkgs.sh above); this catches anything installed after it.
RUN kver="$(cd /usr/lib/modules && echo *)" \
    && mixed="$(rpm -qa --qf '%{SOURCERPM} %{VERSION}-%{RELEASE} %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' \
         | awk -v vr="${kver%.*}" '$1 ~ /^kernel-[0-9]/ && $2 != vr {print $3}')" \
    && if [ -n "$mixed" ]; then echo "kernel packages not on $kver: $mixed" >&2; exit 1; fi

# Wi-Fi firmware (Intel AX211 = iwlwifi-so-a0-gf-a0, Realtek rtw89, MediaTek mt79xx): vendor firmware is split into
# subpackages, so fail the build if any is missing rather than shipping an image with no Wi-Fi.
RUN rpm -q iwlwifi-mvm-firmware realtek-firmware mt7xxx-firmware >/dev/null \
    && ls /usr/lib/firmware/iwlwifi-so-a0-gf-a0-*.ucode* /usr/lib/firmware/iwlwifi-so-a0-gf-a0.pnvm* >/dev/null

# Signed updates: the policy refuses an unsigned OS image (ADR 0026). A missing key would refuse every image, so
# fail the build instead.
RUN test -s /usr/share/oculus/keys/oculus-os.pub && test -s /usr/share/oculus/keys/oculus-os-backup.pub \
    && grep -q 'BEGIN PUBLIC KEY' /usr/share/oculus/keys/oculus-os.pub \
    && grep -q 'BEGIN PUBLIC KEY' /usr/share/oculus/keys/oculus-os-backup.pub \
    && jq -e '.default[0].type == "reject" and .transports.docker["ghcr.io/oculus-desktop/os-image"][0].type == "sigstoreSigned"' \
         /etc/containers/policy.json >/dev/null \
    && grep -q 'use-sigstore-attachments: true' /etc/containers/registries.d/oculus.yaml

# Developer platform: the tools and units the docs promise must exist (see docs/adr/0010-developer-platform.md).
RUN mise --version >/dev/null \
    && rpm -q git gh git-lfs git-delta difftastic git-credential-manager mkcert nss-tools podman-docker podman-compose gcr >/dev/null \
    && test -x /usr/libexec/oculus-session-env \
    && test -e /usr/lib/systemd/user/gcr-ssh-agent.socket \
    && test -e /usr/lib/systemd/user/podman.socket \
    && test "$(systemctl --global is-enabled gcr-ssh-agent.socket podman.socket oculus-session-env.service | sort -u)" = enabled

# Keyring: the helper must be built against the oo7 version of the installed programs (both read the same files), and the
# greetd hook needs its SELinux label.
RUN crate="$(rpm -q --provides oculus-keyring | sed -n 's/^bundled(crate(oo7)) = //p')" && test -n "$crate" \
    && test "$(rpm -q --qf '%{VERSION}\n' oo7-daemon oo7-portal oo7-cli pam_oo7 git-credential-oo7 | sort -u)" = "$crate" \
    && test -x /usr/libexec/oculus-keyring && test -x /usr/libexec/oculus-keyring-pam-auth \
    && matchpathcon -n /usr/libexec/oculus-keyring-pam-auth | grep -q ':xdm_unconfined_exec_t:'

# PIN sign-in: the module the greetd and lock screen PAM stacks name, and its service
RUN test -x /usr/libexec/oculus-pin && test -e /usr/lib64/security/pam_oculus_pin.so \
    && test "$(systemctl is-enabled oculus-pin.socket)" = enabled \
    && test -x /usr/libexec/oculus-passkey && test -x /usr/libexec/oculus-passkeys \
    && test "$(systemctl is-enabled oculus-passkey.socket)" = enabled \
    && test -s /usr/share/publicsuffix/public_suffix_list.dat \
    && grep -q 'pam_oculus_pin.so local-only' /etc/pam.d/polkit-1

# Frame holder between the greeter and the session (ADR 0035)
RUN test -x /usr/libexec/oculus-afterimage && test "$(systemctl is-enabled oculus-afterimage.socket)" = enabled

# The login screen takes over from the boot splash without a black screen (rootfs/etc/systemd/system/greetd.service
# needs the helper to know --from-splash and to ship the units that end the splash), and GRUB stays hidden.
RUN systemctl cat greetd.service | grep -q 'oculus-afterimage --from-splash' \
    && test -e /usr/lib/systemd/system/oculus-splash-quit.service \
    && test -e /usr/lib/systemd/system/oculus-splash-failsafe.timer \
    && test "$(systemctl is-enabled oculus-boot-menu.service)" = enabled \
    && test "$(systemctl is-enabled oculus-boot-good.timer)" = enabled

# Tailscale: installed but opt-in (disabled), with the helper, polkit rule and firewalld zone the integration relies on.
RUN rpm -q tailscale oculus-tailscale >/dev/null \
    && test -e /usr/lib/systemd/system/tailscaled.service \
    && test -x /usr/libexec/oculus-tailscale \
    && test -e /usr/lib/firewalld/zones/tailscale.xml \
    && test "$(systemctl is-enabled tailscaled.service 2>/dev/null || true)" != enabled \
    && grep -qx '\[Service\]' /usr/lib/systemd/user/com.oculusdesktop.tailscale.service \
    && test "$(systemctl --global is-enabled com.oculusdesktop.tailscale.service)" = enabled

# Parental controls across devices (oculus-family). A parent's remote administrator account is refused at local screens:
# greetd has the line in our own PAM file; login (consoles, kmscon) and su are Fedora's files, so it is added here, before
# the first account rule (su-l includes su). Fails the build if a file changed shape.
RUN for f in login su; do \
        sed -i '0,/^account/s//account    requisite    pam_succeed_if.so quiet user notingroup oculus-remote-admin\naccount/' /etc/pam.d/$f \
        && grep -q 'notingroup oculus-remote-admin' /etc/pam.d/$f || exit 1; \
    done \
    && grep -q 'notingroup oculus-remote-admin' /etc/pam.d/greetd \
    && getent group oculus-remote-admin >/dev/null \
    && test -e /usr/lib64/security/pam_oculus_family.so \
    && grep -q pam_oculus_family /etc/pam.d/greetd \
    && grep -q pam_oculus_family /etc/pam.d/pantheon-screenlock \
    && grep -q pam_oculus_family /etc/pam.d/pantheon-screenlock-remote \
    && test "$(systemctl is-enabled oculus-familyd.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-family-agent.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-activityd.service)" = enabled

# Pairing between a person's own computers (oculus-pairing): the system service starts on its first call, the session
# agent answers the person's own computers. The Tailscale zone opens its ports (oculus-pairing firewalld service).
RUN test -x /usr/libexec/oculus-pairingd \
    && test -x /usr/bin/oculus-pairing-bridge \
    && test "$(systemctl --global is-enabled oculus-pairing-agent.service)" = enabled \
    && grep -q 'port="47633"' /usr/lib/firewalld/services/oculus-pairing.xml \
    && grep -q 'port="3392"' /usr/lib/firewalld/services/oculus-pairing.xml \
    && test -e /usr/lib64/switchboard-3/network/libcom.oculusdesktop.settings.pairing.so

# Fonts for everyone (oculus-fontsd). /usr/local is part of the read-only image, so its fonts folder is where a mount
# puts the one in /var, which fontconfig and every Flatpak then read. It must be a real folder: WebKitGTK's sandbox
# cannot mount onto a link.
RUN mkdir -p /usr/local/share/fonts \
    && test ! -L /usr/local/share/fonts \
    && systemctl enable usr-local-share-fonts.mount \
    && test -x /usr/libexec/oculus-fontsd \
    && test -s /usr/lib/tmpfiles.d/oculus-fonts.conf

# Apps follow the OS image before anyone logs in (oculus-app-sync).
RUN python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' /usr/libexec/oculus-app-sync \
    && test -x /usr/libexec/oculus-app-sync && test -s /usr/share/oculus/replaced.list \
    && command -v nm-online rpm-ostree plymouth >/dev/null \
    && test "$(systemctl is-enabled oculus-app-sync.service oculus-app-sync-gate.service oculus-app-prefetch.path | sort -u)" = enabled

# Services that Flatpaks ship (oculus-app-services)
RUN test "$(systemctl is-enabled oculus-app-servicesd.service)" = enabled \
    && test "$(systemctl is-enabled oculus-app-services-boot.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-app-services-agent.service)" = enabled

# Lighting (oculus-lighting). OpenRGB runs only as its own user on a Unix socket, never upstream's root TCP service.
RUN test "$(systemctl is-enabled oculus-lightingd.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-lighting-audio.service)" = enabled \
    && test ! -e /usr/lib/systemd/system/openrgb.service \
    && grep -qx 'User=oculus-rgb' /usr/lib/systemd/system/oculus-openrgb.service \
    && ! grep -q uaccess /usr/lib/udev/rules.d/60-openrgb.rules

# Android apps (oculus-android): installed but opt-in. Fedora enables Waydroid's service on install; a machine that never
# sets Android up must not run it. The device manager carries parental controls into Android.
RUN rpm -q oculus-android waydroid waydroid-selinux >/dev/null \
    && test "$(systemctl is-enabled waydroid-container.service 2>/dev/null || true)" != enabled \
    && test -s /usr/share/oculus-android/dpc.apk \
    && grep -q oculus_parental /usr/lib/waydroid/tools/actions/container_manager.py \
    && grep -q nvidia_venus_socket /usr/lib/waydroid/tools/helpers/lxc.py \
    && test -s /usr/share/oculus-app-services/units.d/oculus-android.ini \
    && semodule -l | grep -qx oculus-android \
    && semodule -l | grep -qx oculus-action \
    && semodule -l | grep -qx oculus-afterimage \
    && semodule -l | grep -qx oculus-coredump

# Audio sharing between your own devices (oculus-audio-network): off until turned on in Sound settings, only on the tailnet.
RUN rpm -q oculus-audio-network >/dev/null \
    && test -x /usr/bin/com.oculusdesktop.audionetwork \
    && test -e /usr/lib/firewalld/services/oculus-audio-network.xml \
    && grep -q 'oculus-audio-network' /usr/lib/firewalld/zones/tailscale.xml \
    && ! grep -rq 'oculus-audio-network' /usr/lib/firewalld/zones/public.xml 2>/dev/null \
    && test "$(systemctl --global is-enabled com.oculusdesktop.audionetwork.service)" = enabled

# Mouse and keyboard features (oculus-devices): udev starts the service when a supported device appears
RUN test -e /usr/lib/udev/rules.d/70-oculus-devices.rules \
    && test -x /usr/libexec/oculus-devicesd \
    && test -x /usr/bin/setfacl

# What this release has for apps' services: signing checks apps against it, and an older system asks before upgrading
# to this one (oculus-upgrade-check). The workflow also puts it on the image, as the label org.oculus.provides.
RUN oculus-app-access provides > /usr/share/oculus-app-services/provides \
    && grep -q '^version ' /usr/share/oculus-app-services/provides \
    && grep -qx 'library libglib-2.0.so.0' /usr/share/oculus-app-services/provides \
    && test -x /usr/libexec/oculus-upgrade-check

RUN bootc container lint
