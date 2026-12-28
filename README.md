# os-image

The core of **Oculus Desktop**: a `fedora-bootc` `Containerfile`, root filesystem overlays, `dconf` defaults and the CI that builds, lints, signs and publishes the OS as an OCI image at `ghcr.io/oculus-desktop/os-image`.

## Why this repo exists
Instead of installing packages one at a time, the entire OS is defined here as a reproducible container image built on Fedora's official `fedora-bootc` base. See [ADR 0001](https://github.com/oculus-desktop/docs/blob/main/adr/0001-fedora-bootc-base.md).

## Layering

The image is built in tiers ordered by how often their inputs change, so an Oculus-only change ships only Oculus bytes (about 3% of the image, ~130 MB) and CI rebuilds only what changed. See [`ci/README.md`](ci/README.md).

| Tier | Layer | Contents | Rebuilt when |
|---|---|---|---|
| 0 | Base | `quay.io/fedora/fedora-bootc` (composefs root) | Fedora publishes it |
| 1 | `os-image-base` (published image) | pinned kernel, RPM Fusion/codecs, Pantheon and system-tool dependencies from Fedora, NVIDIA userspace and the Universal Blue kmod. Rechunked so layers hold whole packages | its fingerprint changes, or `dnf upgrade` finds Fedora updates (daily check) |
| 2 | Oculus | `oculus-*` RPMs, `rootfs/` overlays (presets, `modules-load.d`, dconf, the Oculus Flatpak remote, the first-boot app installer), initramfs | every Oculus change |
| 3 | Validation | `bootc container lint` | every build |

```text
rootfs/etc/modules-load.d/ntsync.conf          load ntsync at boot
rootfs/etc/dconf/db/local.d/00-oculus-defaults Pantheon + Epiphany defaults, default wallpaper
rootfs/etc/plymouth/plymouthd.conf             Theme=oculus (theme ships in oculus-plymouth-theme)
rootfs/etc/systemd/system/greetd.service       takes over from the boot splash without a black screen (oculus-afterimage)
rootfs/usr/libexec/oculus-boot-menu            hides GRUB's menu (Esc opens it; shown after a failed boot and for dual boot)
rootfs/usr/lib/systemd/system-preset/80-oculus.preset  greetd, homed, stratisd, podman.socket, oculus-mkcert-ca
rootfs/usr/libexec/oculus-greetd-config        greetd start: greeter, or first-boot setup while no user exists
```

## Build and test locally
```bash
podman build -t localhost/oculus-os:dev .
podman run --rm localhost/oculus-os:dev bootc container lint
```

To boot it, build a disk image with the [`installer`](https://github.com/oculus-desktop/installer) repo.

## Switch an existing bootc system
```bash
sudo bootc switch ghcr.io/oculus-desktop/os-image:latest
sudo systemctl reboot
```
Roll back with `sudo bootc rollback`. To verify signatures, use `cosign verify` with the GitHub OIDC identity of this repo's workflow.

## OS updates
`bootc-fetch-apply-updates.timer` is enabled and, through the drop-in `rootfs/etc/systemd/system/bootc-fetch-apply-updates.service.d/stage-only.conf`, runs `bootc upgrade --quiet`: new images are **staged** and never applied or rebooted automatically. The user service `oculus-update-notifier` (`rootfs/usr/libexec/oculus-update-notifier`, hourly) sends one "Oculus Desktop Update Ready" notification per staged digest with a "Restart Now" action. `50-oculus-bootc.rules` lets active local `wheel` users run `pkexec bootc status|upgrade|rollback` and reboot without repeated prompts; System Settings → System drives these. `oculus-familyd` writes the same grant (minus rollback) for supervised accounts into `47-oculus-family.rules`, so a child installs updates without asking a parent. Test the notifier with `tests/test-update-notifier.sh`.

Both the background stage and Settings first run `oculus-upgrade-check`: the image to come says what it has for apps' services (label `org.oculus.provides`, from `oculus-app-access provides`), and while an installed app could not run with that, nothing is downloaded. The apps are listed in `/run/oculus/upgrade-blocked`. `bootc` in a terminal is not held back. Test it with `tests/test-upgrade-check.sh`.

systemd-homed shrinks a LUKS home at shutdown and grows it at login. The drop-in `systemd-homed-activate.service.d/10-oculus.conf` gives that shrink up to 15 minutes instead of the default stop timeout, and `rootfs/usr/libexec/oculus-home-grow` (run before `user@.service`) grows a filesystem that an interrupted shrink left small. Test: `tests/test-home-grow.sh`.

On an encrypted disk, homes are Btrfs subvolumes instead (ADR 0028). `oculus-home-migrate` moves an existing LUKS home at its owner's next sign-in (`pam_oculus_home_migrate` passes progress to the login screen), and `oculus-encrypt-offer` answers the login screen's offers to encrypt the disk and to exchange a letter recovery key for words. Tests: `tests/test-home-default-storage.sh`, `tests/test-recovery-words.sh`, and `tests/vm/home-move.sh` (as root, in a VM). The migration service and its PAM module are the `oculus-home-migrate` package.

systemd-homed writes `~/.identity` with the wrong owner when it updates a signed-in account with a subvolume home, after which signing in fails with "Value too large for defined data type". `oculus-home-identity` repairs that at boot and after every account change. Test: `tests/test-home-identity.sh`.

> TODO(verify): metered-network gating of the fetch timer and the Settings URI used by the notifier's default action need checking on a running system.

## CI
`.github/workflows/build-and-push.yml` builds with podman, lints, pushes to GHCR and signs with keyless `cosign`. Pull requests build and lint only. After the first push, set the GHCR package visibility to public.

## Crashes

`systemd-coredump` keeps what crashed (`coredumpctl list`). Everything compiled in the image comes from a package (the build fails otherwise, `ci/check-compiled-packaged.sh`), and the symbols of what Oculus builds are published per build-id by CI. `oculus-debuginfod` serves them to debuggers on this computer, next to Fedora's debuginfod. `oculus-coredump-debug [PID]` opens a crash in gdb, from the toolbox when the system has none; `flatpak-coredumpctl` does the same inside a Flatpak app's sandbox.

## Pantheon packages
Fedora does not ship Pantheon. The desktop originated at elementary OS; it has been heavily modified and is now maintained by Oculus. The RPMs are built from our `oculus-*` repositories by [`packages`](https://github.com/oculus-desktop/packages) and published to GHCR as `ghcr.io/oculus-desktop/pantheon-repo`. The `Containerfile` bind-mounts that image during the build. To test locally with your own repo image: `podman build --build-arg PANTHEON_REPO_IMAGE=localhost/pantheon-repo -t localhost/oculus-os:dev .` (add `--isolation=chroot` under rootless podman on WSL).

## Package lists and Containerfile notes

`packages/fedora.list` is what tier 1 installs from Fedora, `packages/oculus.list` what tier 2 installs from
`oculus-desktop/packages`. Add a package to one of them; each tier installs its list in one `dnf` run.

- Nothing from RPM Fusion's codecs is in the image: the patent-encumbered ones are the opt-in "Extra Codecs" app.
  `--enable-repo=fedora-cisco-openh264` brings Cisco's OpenH264.
- The kernel is pinned to the one the akmods were built for (`nvidia/README.md`).
- Tier 2 runs `dnf upgrade` for our rebuilds of Fedora packages, because `install` leaves an installed package alone.
  A rebuild that must never ship as Fedora's build has an `rpm -q ... | grep .oculus` check next to it.
- Tailscale and Waydroid are installed but off until the user turns them on; OpenRGB never runs upstream's root service.
- SSH is answered on the tailnet only; the Firewall page can open it elsewhere.
- The initramfs is built reproducibly, so an unchanged one is not downloaded again.

## Locales

`/usr` is read-only on a deployed bootc system, so the Language & Region panel (`oculus-settings-locale`)
never installs packages: it switches between locales that exist in the image (via
`systemd-localed` and AccountsService). Locales come from `glibc-langpack-*` packages, listed in
`packages/fedora.list` (`en de fr es it pt nl pl ru uk tr sv ja ko zh ar he hi`). To offer another language,
add its `glibc-langpack-<lang>` there, or install `glibc-all-langpacks` to offer everything. See
`oculus-settings-locale/docs/FEDORA.md` for details.

## Developer platform
See [ADR 0010](../docs/adr/0010-developer-platform.md). In short: git/gh/delta/difftastic and everyday CLI tools in tier 1; `mise`
(COPR, newest at every build) in tier 2 with a `command_not_found` fallback listed in `rootfs/usr/share/oculus/mise-tools.list`;
`mup` (`MISE_MINIMUM_RELEASE_AGE=0 mise up`) updates every mise tool at once, while Software updates the global ones;
`gcr-ssh-agent` + oo7 for SSH keys and commit signing; one machine-wide mkcert CA (`oculus-mkcert-ca.service`) for
`https://*.localhost`; user `podman.socket` with `DOCKER_HOST`/Testcontainers variables exported by `oculus-session-env.service`;
`oculus-dev doctor` checks all of it. `oculus-dev sdk` installs the app SDK and Flatpak Builder from Oculus Apps. Test: `tests/test-dev-tooling.sh`.

## Gaming hardware drivers
`drivers/install.sh` installs Universal Blue's prebuilt `xone`, `xpadneo`, `openrazer` and `v4l2loopback` modules,
signed with the same key as the NVIDIA ones; CI picks them by digest for the same kernel (`UBLUE_AKMODS`).
`oculus-nvidia-mok` asks for the Secure Boot approval only when such hardware is present. The Xbox wireless adapter's
firmware is not in the image; `oculus-xbox-firmware` downloads it on the user's request (docs ADR 0013).

## System services behind the settings panels

| Panel | Backend | Image package |
|---|---|---|
| Security & Privacy → Firewall | `org.fedoraproject.FirewallD1` | `firewalld` |
| Date & Time | `systemd-timedated` + `chronyd` | `chrony` |
| Language & Region | `systemd-localed`, AccountsService | `accountsservice`, `glibc-langpack-*` |
| Power | `upower`, `tuned-ppd`, gala `BrightnessManager` | `upower`, `tuned-ppd` |
| Virtual machines | QEMU/KVM (GTK display, virtio-gpu GL, PipeWire audio), UEFI, swtpm, virtiofsd, arm64 emulation and binfmt, `vhost_vsock`/`vhost_net`; `oculus-vm` | `qemu-system-x86`, `qemu-img`, `edk2-ovmf`, `swtpm`, `virtiofsd`, `passt`, `qemu-system-aarch64-core`, `qemu-user-static-aarch64`; `modules-load.d/vhost-*.conf` |

## greetd integration notes (Fedora 45)

- PAM: `/etc/pam.d/greetd` (user login: system-auth/postlogin, pam_selinux, pam_oculus_family, keyring unlock),
  `greetd-greeter` (greeter session), `pantheon-screenlock` (lock-screen unlock, auth only). `with-systemd-homed`
  is enabled in the authselect profile so every stack gets `pam_systemd_home.so`. `pam_oo7` comes from the `pam_oo7`
  package, `pam_oculus_family` (Screen Time, also in the lock screen stacks) from `oculus-family`.
- Keyring (oculus-desktop/oculus-keyring): with a TPM, the `oculus-keyring-pam-auth` hook moves the `login` keyring to a
  TPM-sealed key at login and `pam_oo7` is skipped for the session; without one, `pam_oo7` unlocks it with the password.
- logind metadata: greetd puts the greeter's `start_session` env, `XDG_SEAT=seat0`, `XDG_VTNR` and `XDG_SESSION_CLASS`
  (`greeter` for the greeter, `user` otherwise) into the PAM environment before `pam_open_session`
  (greetd 0.10.3 `session/worker.rs`), so `pam_systemd` registers a Wayland graphical session; no seatd.
- SELinux: `/usr/bin/greetd` is `xdm_exec_t` on Fedora 45 and `greetd-selinux` allows `xdm_t` -> `unconfined_t`;
  `xdm_t` can read `accountsd_var_lib_t` (AccountsService) and `var_lib_t` (`/var/lib/oculus-greeter`). Our own module
  (`/usr/share/oculus/selinux/oculus-keyring.cil`) labels the keyring auth hook, lets `passwd` talk to homed, and lets
  `accounts-daemon` save homed users' preferences.
- Fedora rebuilds: `ci/check-rebuilds.sh` fails the build when Fedora has a newer version of a package that
  oculus-desktop/packages rebuilds (mutter, gvfs, gnome-settings-daemon, gnome-remote-desktop, rust-oo7), until the spec there is updated.

## First boot and Live ISO
A fresh install has no user. While `/var/lib/oculus/initial-setup.done` is missing and no regular user exists,
`greetd` starts the `oculus-initial-setup` session (user `oculus-setup`) instead of the greeter; it creates the
first user with systemd-homed and restarts greetd. The Live ISO is built from this image by
[`installer`](https://github.com/oculus-desktop/installer); `liveuser` and autologin exist only there.

## Release chain
`packages` (`pantheon-repo-updated`) or a push to `main` or the nightly schedule rebuilds this image; after signing it
sends `os-image-release` to `installer`. See the release pipeline doc in `oculus-desktop/docs`.
