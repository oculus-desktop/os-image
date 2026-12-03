# syntax=docker/dockerfile:1
# Oculus Desktop: Pantheon on fedora-bootc.
# TODO(verify): confirm the tag exists; fall back to the latest stable fedora-bootc.
ARG FEDORA_VERSION=44
FROM quay.io/fedora/fedora-bootc:${FEDORA_VERSION}

LABEL org.opencontainers.image.title="Oculus Desktop" \
      org.opencontainers.image.source="https://github.com/oculus-desktop/os-image" \
      containers.bootc="1"

# ---------------------------------------------------------------------------
# 1. Codecs: RPM Fusion + Cisco OpenH264 + GStreamer (for Epiphany playback)
# ---------------------------------------------------------------------------
# TODO(verify): free vs. nonfree repos and exact GStreamer plugin package names.
RUN dnf -y install \
      "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
    && dnf -y config-manager setopt fedora-cisco-openh264.enabled=1 \
    && dnf -y install \
      gstreamer1-plugins-base gstreamer1-plugins-good gstreamer1-plugins-bad-free \
      gstreamer1-plugins-bad-freeworld gstreamer1-plugins-ugly gstreamer1-libav \
      openh264 gstreamer1-plugin-openh264 mozilla-openh264 \
    && dnf clean all

# ---------------------------------------------------------------------------
# 2. Pantheon desktop
# ---------------------------------------------------------------------------
# TODO(verify): package names against Fedora 44 (e.g. "elementary-*" naming, greeter).
RUN dnf -y install \
      pantheon-session-settings gala wingpanel switchboard \
      elementary-files elementary-terminal elementary-icon-theme elementary-gtk-theme \
      lightdm pantheon-greeter \
    && dnf clean all

# ---------------------------------------------------------------------------
# 3. System tools
# ---------------------------------------------------------------------------
# TODO(verify): "oo7" and "kmscon" availability in Fedora repos / COPR (see oculus-desktop/packages).
RUN dnf -y install \
      epiphany flatpak kmscon malcontent oo7 stratisd stratis-cli podman \
    && dnf clean all

# ---------------------------------------------------------------------------
# 4. System overlays (systemd presets, modules-load, dconf defaults, Flathub)
# ---------------------------------------------------------------------------
# bootc images keep vendor config in /usr/etc; it is merged into /etc at deploy time.
COPY rootfs/ /
RUN mkdir -p /etc/dconf/profile \
    && cp -a /usr/etc/dconf/. /etc/dconf/ \
    && printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user \
    && dconf update \
    && systemctl preset-all --preset-mode=enable-only \
    && flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo || true

# ---------------------------------------------------------------------------
# 5. Final validation
# ---------------------------------------------------------------------------
RUN bootc container lint
