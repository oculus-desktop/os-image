# syntax=docker/dockerfile:1
# Oculus Desktop: Pantheon on fedora-bootc. Notes: README.md, ci/README.md, nvidia/README.md.
ARG FEDORA_VERSION=45
# The dnf repository of Oculus packages (oculus-desktop/packages)
ARG PANTHEON_REPO_IMAGE=ghcr.io/oculus-desktop/pantheon-repo:latest
# 0 only for a local test against an unsigned repo
ARG PANTHEON_REPO_GPGCHECK=1
# Universal Blue's signed NVIDIA modules and driver RPMs; they decide the kernel
ARG NVIDIA_AKMODS=ghcr.io/ublue-os/akmods-nvidia-open:main-${FEDORA_VERSION}
# Optional: assert the image kernel
ARG KERNEL_VERSION=
# Universal Blue's gaming hardware modules, for the same kernel
ARG UBLUE_AKMODS=ghcr.io/ublue-os/akmods:main-${FEDORA_VERSION}
# Optional: assert the driver version
ARG NVIDIA_VERSION=
# Tier 1 image; CI passes the published one (ci/ensure-tier.sh)
ARG FEDORA_TIER=fedora-tier
FROM ${PANTHEON_REPO_IMAGE} AS pantheon-repo

# ---------------------------------------------------------------------------
# Akmods, and a base pinned to their kernel
# ---------------------------------------------------------------------------
FROM ${NVIDIA_AKMODS} AS nvidia-out
FROM ${UBLUE_AKMODS} AS drivers-out

FROM quay.io/fedora/fedora-bootc:${FEDORA_VERSION} AS base
ARG KERNEL_VERSION
RUN --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=nvidia-out,source=/rpms,target=/nvidia-out \
    /nvidia/pin-kernel.sh /nvidia-out "${KERNEL_VERSION}"

# ---------------------------------------------------------------------------
# What tier 1 will hold (packages/*.list), without installing it
# ---------------------------------------------------------------------------
FROM quay.io/fedora/fedora-bootc:${FEDORA_VERSION} AS resolve
ARG PANTHEON_REPO_GPGCHECK
RUN --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=packages,target=/packages \
    --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    --mount=type=bind,from=nvidia-out,source=/rpms,target=/nvidia-out \
    --mount=type=bind,from=drivers-out,source=/rpms,target=/drivers-out \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && python3 -I /ci/resolve-tier.py --fedora /packages/fedora.list --oculus /packages/oculus.list \
         --nvidia-rpms /nvidia-out --driver-rpms /drivers-out --out /tier1

# ---------------------------------------------------------------------------
# TIER 1: Fedora and NVIDIA. Nothing Oculus-built belongs here but what the NVIDIA step needs.
# ---------------------------------------------------------------------------
FROM base AS fedora-tier
ARG PANTHEON_REPO_GPGCHECK
LABEL org.opencontainers.image.source="https://github.com/oculus-desktop/os-image"

RUN --mount=type=bind,from=resolve,source=/tier1,target=/tier1 \
    dnf -y upgrade --exclude='kernel*' --exclude=python3-perf \
    && dnf -y install --enable-repo=fedora-cisco-openh264 $(cat /tier1/install) \
    && dnf clean all

RUN --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=nvidia-out,source=/rpms,target=/nvidia-out \
    --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && /nvidia/install-userspace.sh /nvidia-out

RUN --mount=type=bind,source=drivers,target=/drivers \
    --mount=type=bind,source=nvidia,target=/nvidia \
    --mount=type=bind,from=drivers-out,source=/rpms,target=/drivers-out \
    /drivers/install.sh /drivers-out

RUN --mount=type=bind,source=nvidia,target=/nvidia /nvidia/sync-kernel-pkgs.sh

RUN --mount=type=bind,from=resolve,source=/tier1,target=/tier1 \
    --mount=type=bind,source=ci,target=/ci \
    /ci/check-tier-versions.sh /tier1/versions

# ---------------------------------------------------------------------------
# TIER 2: the Oculus layers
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

ARG SSM_PLUGIN_VERSION=1.2.896.0
ARG SSM_PLUGIN_SHA256=89a4a07fcb92169bdd2f07c2531acd11b84857338172e7638964aaa08fd5f0e3
RUN --mount=type=bind,from=pantheon-repo,source=/repo,target=/localrepo \
    --mount=type=bind,source=ci,target=/ci \
    --mount=type=bind,source=packages,target=/packages \
    --mount=type=bind,source=rootfs/usr/share/oculus/keys,target=/oculus-keys \
    PANTHEON_REPO_GPGCHECK=${PANTHEON_REPO_GPGCHECK} /ci/write-pantheon-repo.sh \
    && printf '[copr-jdxcode-mise]\nname=mise (COPR jdxcode/mise, build-time)\nbaseurl=https://download.copr.fedorainfracloud.org/results/jdxcode/mise/fedora-$releasever-$basearch/\ngpgcheck=1\ngpgkey=https://download.copr.fedorainfracloud.org/results/jdxcode/mise/pubkey.gpg\nenabled=1\nskip_if_unavailable=0\n' > /etc/yum.repos.d/copr-jdxcode-mise.repo \
    && test "$(uname -m)" = x86_64 \
    && curl -fsSL -o /tmp/session-manager-plugin.rpm "https://s3.amazonaws.com/session-manager-downloads/plugin/${SSM_PLUGIN_VERSION}/linux_64bit/session-manager-plugin.rpm" \
    && echo "${SSM_PLUGIN_SHA256}  /tmp/session-manager-plugin.rpm" | sha256sum -c - \
    && dnf -y install $(cat /packages/oculus.list) mise /tmp/session-manager-plugin.rpm \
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
    ; rc=$?; rm -f /etc/yum.repos.d/oculus-pantheon.repo /etc/yum.repos.d/copr-jdxcode-mise.repo /tmp/session-manager-plugin.rpm; dnf clean all; exit $rc

# ---------------------------------------------------------------------------
# No GNOME session
# ---------------------------------------------------------------------------
RUN ! ls /usr/share/wayland-sessions/ /usr/share/xsessions/ 2>/dev/null | grep -q '^gnome' \
    && test -e /usr/share/wayland-sessions/pantheon-wayland.desktop \
    && test -z "$(rpm -qa gnome-shell gdm gnome-tour)"

# ---------------------------------------------------------------------------
# System configuration
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Fedora's install counter
# ---------------------------------------------------------------------------
RUN fedora="$(. /usr/lib/os-release && echo "$BASE_VERSION_ID")" && test -n "$fedora" \
    && mkdir -p /usr/lib/oculus/countme-repos \
    && cp /usr/share/dnf5/repos.d/*.repo /usr/lib/oculus/countme-repos/ \
    && sed -i "/^metalink=/s/\$releasever/$fedora/g" /usr/lib/oculus/countme-repos/*.repo \
    && grep -qx "metalink=.*repo=fedora-$fedora&arch=.*" /usr/lib/oculus/countme-repos/fedora.repo \
    && grep -qx "metalink=.*repo=updates-released-f$fedora&arch=.*" /usr/lib/oculus/countme-repos/fedora-updates.repo \
    && grep -qx 'countme=1' /usr/lib/oculus/countme-repos/fedora.repo \
    && grep -qx 'countme=1' /usr/lib/oculus/countme-repos/fedora-updates.repo

# ---------------------------------------------------------------------------
# Hide in-image apps from optional Flatpak remotes
# ---------------------------------------------------------------------------
RUN mkdir -p /usr/share/oculus/filters \
    && { echo '# Generated at image build time: apps this image ships as RPMs (from their AppStream metainfo)'; \
         cat /usr/share/metainfo/*.xml /usr/share/appdata/*.xml 2>/dev/null | grep -o '<id[^>]*>[^<]*</id>' \
           | sed -E 's#</?id[^>]*>##g; s#\.desktop$##' | sort -u | sed 's/^/deny /'; } \
       > /usr/share/oculus/filters/in-image-apps.filter

# ---------------------------------------------------------------------------
# Firewall
# ---------------------------------------------------------------------------
RUN test "$(readlink /etc/firewalld/firewalld.conf)" = firewalld-workstation.conf \
    && test "$(firewall-offline-cmd --get-default-zone)" = FedoraWorkstation \
    && firewall-offline-cmd --check-config \
    && ! firewall-offline-cmd --zone=FedoraWorkstation --list-services | grep -qw ssh \
    && firewall-offline-cmd --zone=tailscale --list-services | grep -qw ssh \
    && systemctl is-enabled firewalld.service

# ---------------------------------------------------------------------------
# Initramfs
# ---------------------------------------------------------------------------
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
# Final validation
# ---------------------------------------------------------------------------
RUN missing="$(grep -vE '^\s*(#|$)' /usr/share/oculus/required-packages.txt | while read -r p; do rpm -q --quiet "$p" || echo "$p"; done)" \
    && if [ -n "$missing" ]; then echo "missing required Oculus packages: $missing" >&2; exit 1; fi \
    && foreign="$(rpm -qa --qf '%{NAME}\n' | grep -E '^(pantheon-|elementary-|switchboard|wingpanel|gala$|sideload$|plank|xdg-desktop-portal-pantheon)' || true)" \
    && if [ -n "$foreign" ]; then echo "non-Oculus Pantheon packages installed: $foreign" >&2; exit 1; fi \
    && devel="$(rpm -qa --qf '%{NAME}\n' | grep -- '-devel$' || true)" \
    && if [ -n "$devel" ]; then echo "development packages installed (a runtime package probably ships a .pc file): $devel" >&2; exit 1; fi

RUN --mount=type=bind,source=ci,target=/ci /ci/check-compiled-packaged.sh

RUN --mount=type=bind,source=ci,target=/ci /ci/check-agent-skills.sh

RUN kver="$(cd /usr/lib/modules && echo *)" \
    && nv="$(cat /usr/share/oculus/nvidia-version)" \
    && test "$(modinfo -k "$kver" -F version nvidia)" = "$nv" \
    && { [ -z "${NVIDIA_VERSION}" ] || test "$nv" = "${NVIDIA_VERSION}"; } \
    && { [ -z "${KERNEL_VERSION}" ] || test "$kver" = "${KERNEL_VERSION}"; } \
    && lsinitrd "/usr/lib/modules/$kver/initramfs.img" | grep -Eq 'nvidia-drm\.ko' \
    && modinfo -k "$kver" -F signer nvidia | grep -qx 'ublue kernel' \
    && rpm -q nvidia-driver libcublas >/dev/null

RUN kver="$(cd /usr/lib/modules && echo *)" \
    && mixed="$(rpm -qa --qf '%{SOURCERPM} %{VERSION}-%{RELEASE} %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' \
         | awk -v vr="${kver%.*}" '$1 ~ /^kernel-[0-9]/ && $2 != vr {print $3}')" \
    && if [ -n "$mixed" ]; then echo "kernel packages not on $kver: $mixed" >&2; exit 1; fi

RUN rpm -q iwlwifi-mvm-firmware realtek-firmware mt7xxx-firmware >/dev/null \
    && ls /usr/lib/firmware/iwlwifi-so-a0-gf-a0-*.ucode* /usr/lib/firmware/iwlwifi-so-a0-gf-a0.pnvm* >/dev/null

RUN test -s /usr/share/oculus/keys/oculus-os.pub && test -s /usr/share/oculus/keys/oculus-os-backup.pub \
    && grep -q 'BEGIN PUBLIC KEY' /usr/share/oculus/keys/oculus-os.pub \
    && grep -q 'BEGIN PUBLIC KEY' /usr/share/oculus/keys/oculus-os-backup.pub \
    && jq -e '.default[0].type == "reject" and .transports.docker["ghcr.io/oculus-desktop/os-image"][0].type == "sigstoreSigned"' \
         /etc/containers/policy.json >/dev/null \
    && grep -q 'use-sigstore-attachments: true' /etc/containers/registries.d/oculus.yaml

RUN mise --version >/dev/null \
    && rpm -q git gh git-lfs git-delta difftastic git-credential-manager mkcert nss-tools podman-docker podman-compose gcr >/dev/null \
    && test -x /usr/libexec/oculus-session-env \
    && test -e /usr/lib/systemd/user/gcr-ssh-agent.socket \
    && test -e /usr/lib/systemd/user/podman.socket \
    && test "$(systemctl --global is-enabled gcr-ssh-agent.socket podman.socket oculus-session-env.service | sort -u)" = enabled

RUN crate="$(rpm -q --provides oculus-keyring | sed -n 's/^bundled(crate(oo7)) = //p')" && test -n "$crate" \
    && test "$(rpm -q --qf '%{VERSION}\n' oo7-daemon oo7-portal oo7-cli pam_oo7 git-credential-oo7 | sort -u)" = "$crate" \
    && test -x /usr/libexec/oculus-keyring && test -x /usr/libexec/oculus-keyring-pam-auth \
    && matchpathcon -n /usr/libexec/oculus-keyring-pam-auth | grep -q ':xdm_unconfined_exec_t:'

RUN test -x /usr/libexec/oculus-pin && test -e /usr/lib64/security/pam_oculus_pin.so \
    && test "$(systemctl is-enabled oculus-pin.socket)" = enabled \
    && test -x /usr/libexec/oculus-passkey && test -x /usr/libexec/oculus-passkeys \
    && test "$(systemctl is-enabled oculus-passkey.socket)" = enabled \
    && test -s /usr/share/publicsuffix/public_suffix_list.dat \
    && grep -q 'pam_oculus_pin.so local-only' /etc/pam.d/polkit-1

RUN test -x /usr/libexec/oculus-afterimage && test "$(systemctl is-enabled oculus-afterimage.socket)" = enabled

RUN systemctl cat greetd.service | grep -q 'oculus-afterimage --from-splash' \
    && test -e /usr/lib/systemd/system/oculus-splash-quit.service \
    && test -e /usr/lib/systemd/system/oculus-splash-failsafe.timer \
    && test "$(systemctl is-enabled oculus-boot-menu.service)" = enabled \
    && test "$(systemctl is-enabled oculus-boot-good.timer)" = enabled

RUN rpm -q tailscale oculus-tailscale >/dev/null \
    && test -e /usr/lib/systemd/system/tailscaled.service \
    && test -x /usr/libexec/oculus-tailscale \
    && test -e /usr/lib/firewalld/zones/tailscale.xml \
    && test "$(systemctl is-enabled tailscaled.service 2>/dev/null || true)" != enabled \
    && grep -qx '\[Service\]' /usr/lib/systemd/user/com.oculusdesktop.tailscale.service \
    && test "$(systemctl --global is-enabled com.oculusdesktop.tailscale.service)" = enabled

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

RUN test -x /usr/libexec/oculus-pairingd \
    && test -x /usr/bin/oculus-pairing-bridge \
    && test "$(systemctl --global is-enabled oculus-pairing-agent.service)" = enabled \
    && grep -q 'port="47633"' /usr/lib/firewalld/services/oculus-pairing.xml \
    && grep -q 'port="3392"' /usr/lib/firewalld/services/oculus-pairing.xml \
    && test -e /usr/lib64/switchboard-3/network/libcom.oculusdesktop.settings.pairing.so

RUN mkdir -p /usr/local/share/fonts \
    && test ! -L /usr/local/share/fonts \
    && systemctl enable usr-local-share-fonts.mount \
    && test -x /usr/libexec/oculus-fontsd \
    && test -s /usr/lib/tmpfiles.d/oculus-fonts.conf

RUN python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' /usr/libexec/oculus-app-sync \
    && test -x /usr/libexec/oculus-app-sync && test -s /usr/share/oculus/replaced.list \
    && command -v nm-online rpm-ostree plymouth >/dev/null \
    && test "$(systemctl is-enabled oculus-app-sync.service oculus-app-sync-gate.service oculus-app-prefetch.path | sort -u)" = enabled

RUN test "$(systemctl is-enabled oculus-app-servicesd.service)" = enabled \
    && test "$(systemctl is-enabled oculus-app-services-boot.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-app-services-agent.service)" = enabled

RUN test "$(systemctl is-enabled oculus-lightingd.service)" = enabled \
    && test "$(systemctl --global is-enabled oculus-lighting-audio.service)" = enabled \
    && test ! -e /usr/lib/systemd/system/openrgb.service \
    && grep -qx 'User=oculus-rgb' /usr/lib/systemd/system/oculus-openrgb.service \
    && ! grep -q uaccess /usr/lib/udev/rules.d/60-openrgb.rules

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

RUN rpm -q oculus-audio-network >/dev/null \
    && test -x /usr/bin/com.oculusdesktop.audionetwork \
    && test -e /usr/lib/firewalld/services/oculus-audio-network.xml \
    && grep -q 'oculus-audio-network' /usr/lib/firewalld/zones/tailscale.xml \
    && ! grep -rq 'oculus-audio-network' /usr/lib/firewalld/zones/public.xml 2>/dev/null \
    && test "$(systemctl --global is-enabled com.oculusdesktop.audionetwork.service)" = enabled

RUN test -e /usr/lib/udev/rules.d/70-oculus-devices.rules \
    && test -x /usr/libexec/oculus-devicesd \
    && test -x /usr/bin/setfacl

RUN oculus-app-access provides > /usr/share/oculus-app-services/provides \
    && grep -q '^version ' /usr/share/oculus-app-services/provides \
    && grep -qx 'library libglib-2.0.so.0' /usr/share/oculus-app-services/provides \
    && test -x /usr/libexec/oculus-upgrade-check

RUN bootc container lint
