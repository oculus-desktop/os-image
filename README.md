# os-image

The core of **Oculus Desktop**: a `fedora-bootc` `Containerfile`, root filesystem overlays, `dconf` defaults and the CI that builds, lints, signs and publishes the OS as an OCI image at `ghcr.io/oculus-desktop/os-image`.

## Why this repo exists
Instead of installing packages one at a time, the entire OS is defined here as a reproducible container image built on Fedora's official `fedora-bootc` base. See [ADR 0001](https://github.com/oculus-desktop/docs/blob/main/adr/0001-fedora-bootc-base.md).

## Layering

| # | Layer | Contents |
|---|---|---|
| 0 | Base | `quay.io/fedora/fedora-bootc` (composefs root) |
| 1 | Codecs | RPM Fusion, Cisco OpenH264, GStreamer plugins for Epiphany |
| 2 | Desktop | Pantheon: `gala`, `wingpanel`, `switchboard`, `elementary-files`, ... |
| 3 | System tools | `epiphany`, `flatpak`, `kmscon`, `malcontent`, `oo7`, `stratisd`, `podman` |
| 4 | Overlays | `rootfs/` copied over `/`: presets, `modules-load.d`, dconf, Flathub |
| 5 | Validation | `bootc container lint` |

```text
rootfs/usr/etc/modules-load.d/ntsync.conf          load ntsync at boot
rootfs/usr/etc/dconf/db/local.d/00-oculus-defaults Pantheon + Epiphany defaults
rootfs/usr/lib/systemd/system-preset/80-oculus.preset  lightdm, homed, stratisd, podman.socket
```

> Several package names are marked `TODO(verify)` in the `Containerfile`. They must be checked against the target Fedora release.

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

## CI
`.github/workflows/build-and-push.yml` builds with podman, lints, pushes to GHCR and signs with keyless `cosign`. Pull requests build and lint only. After the first push, set the GHCR package visibility to public.
