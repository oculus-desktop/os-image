# os-image

The core of **Oculus Desktop**: a `fedora-bootc` `Containerfile`, root filesystem overlays, `dconf` defaults and the CI that builds, lints, signs and publishes the OS as an OCI image at `ghcr.io/oculus-desktop/os-image`.

## Why this repo exists
Instead of installing packages one at a time, the entire OS is defined here as a reproducible container image built on Fedora's official `fedora-bootc` base. See [ADR 0001](https://github.com/oculus-desktop/docs/blob/main/adr/0001-fedora-bootc-base.md).

## Layering

| # | Layer | Contents |
|---|---|---|
| 0 | Base | `quay.io/fedora/fedora-bootc` (composefs root) |
| 1 | Codecs | RPM Fusion, Cisco OpenH264, GStreamer plugins for Epiphany (a Flatpak) |
| 2 | Desktop | Pantheon: `gala`, `wingpanel`, `switchboard`, `elementary-files`, ... |
| 3 | System tools | `flatpak`, `kmscon`, `malcontent`, `oo7`, `stratisd`, `podman` |
| 4 | Overlays | `rootfs/` copied over `/`: presets, `modules-load.d`, dconf, the Oculus Flatpak remote, the first-boot app installer |
| 5 | Validation | `bootc container lint` |

```text
rootfs/etc/modules-load.d/ntsync.conf          load ntsync at boot
rootfs/etc/dconf/db/local.d/00-oculus-defaults Pantheon + Epiphany defaults, default wallpaper
rootfs/etc/plymouth/plymouthd.conf             Theme=oculus (theme ships in oculus-plymouth-theme)
rootfs/usr/lib/systemd/system-preset/80-oculus.preset  greetd, homed, stratisd, podman.socket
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
`bootc-fetch-apply-updates.timer` is enabled and, through the drop-in `rootfs/etc/systemd/system/bootc-fetch-apply-updates.service.d/stage-only.conf`, runs `bootc upgrade --quiet`: new images are **staged** and never applied or rebooted automatically. The user service `oculus-update-notifier` (`rootfs/usr/libexec/oculus-update-notifier`, hourly) sends one "Oculus Desktop Update Ready" notification per staged digest with a "Restart Now" action. `50-oculus-bootc.rules` lets active local `wheel` users run `pkexec bootc status|upgrade|rollback` and reboot without repeated prompts; System Settings → System drives these. Test the notifier with `tests/test-update-notifier.sh`.

> TODO(verify): metered-network gating of the fetch timer and the Settings URI used by the notifier's default action need checking on a running system.

## CI
`.github/workflows/build-and-push.yml` builds with podman, lints, pushes to GHCR and signs with keyless `cosign`. Pull requests build and lint only. After the first push, set the GHCR package visibility to public.

## Pantheon packages
Fedora does not ship Pantheon. The RPMs are built from our `oculus-*` forks in [`packages`](https://github.com/oculus-desktop/packages) and published to GHCR as `ghcr.io/oculus-desktop/pantheon-repo`. The `Containerfile` bind-mounts that image during the build. To test locally with your own repo image: `podman build --build-arg PANTHEON_REPO_IMAGE=localhost/pantheon-repo -t localhost/oculus-os:dev .` (add `--isolation=chroot` under rootless podman on WSL).

## Locales

`/usr` is read-only on a deployed bootc system, so the Language & Region panel (`oculus-settings-locale`)
never installs packages: it switches between locales that exist in the image (via
`systemd-localed` and AccountsService). Locales come from `glibc-langpack-*` packages, listed in the
`Containerfile` (`en de fr es it pt nl pl ru uk tr sv ja ko zh ar he hi`). To offer another language,
add its `glibc-langpack-<lang>` there, or install `glibc-all-langpacks` to offer everything. See
`oculus-settings-locale/docs/FEDORA.md` for details.

## System services behind the settings panels

| Panel | Backend | Image package |
|---|---|---|
| Security & Privacy → Firewall | `org.fedoraproject.FirewallD1` | `firewalld` |
| Date & Time | `systemd-timedated` + `chronyd` | `chrony` |
| Language & Region | `systemd-localed`, AccountsService | `accountsservice`, `glibc-langpack-*` |
| Power | `upower`, `power-profiles-daemon`, gala `BrightnessManager` | `upower`, `power-profiles-daemon` |

## greetd integration notes (Fedora 45)

- PAM: `/etc/pam.d/greetd` (user login: system-auth/postlogin, pam_selinux, pam_malcontent, pam_oo7 keyring unlock),
  `greetd-greeter` (greeter session), `pantheon-screenlock` (lock-screen unlock, auth only). `with-systemd-homed`
  is enabled in the authselect profile so every stack gets `pam_systemd_home.so`. `pam_oo7` comes from the `pam_oo7`
  package, `pam_malcontent` from `malcontent-pam`.
- logind metadata: greetd puts the greeter's `start_session` env, `XDG_SEAT=seat0`, `XDG_VTNR` and `XDG_SESSION_CLASS`
  (`greeter` for the greeter, `user` otherwise) into the PAM environment before `pam_open_session`
  (greetd 0.10.3 `session/worker.rs`), so `pam_systemd` registers a Wayland graphical session; no seatd.
- SELinux: `/usr/bin/greetd` is `xdm_exec_t` on Fedora 45 and `greetd-selinux` allows `xdm_t` -> `unconfined_t`;
  `xdm_t` can read `accountsd_var_lib_t` (AccountsService) and `var_lib_t` (`/var/lib/oculus-greeter`). No custom
  policy module is needed.

## First boot and Live ISO
A fresh install has no user. While `/var/lib/oculus/initial-setup.done` is missing and no regular user exists,
`greetd` starts the `oculus-initial-setup` session (user `oculus-setup`) instead of the greeter; it creates the
first user with systemd-homed and restarts greetd. The Live ISO is built from this image by
[`installer`](https://github.com/oculus-desktop/installer); `liveuser` and autologin exist only there.

## Release chain
`packages` (`pantheon-repo-updated`) or a push to `main` or the nightly schedule rebuilds this image; after signing it
sends `os-image-release` to `installer`. See the release pipeline doc in `oculus-desktop/docs`.
