# CI: stable layers

Goal: an Oculus-only change should neither rebuild nor re-ship Fedora bytes. Measured on identical Fedora inputs: 3 of 141 layers, 0.13 GB of 4.16 GB, a ~4 minute build (it was 81% of layers, 3.6 GB, ~13 minutes).

## Tiers

- **Tier 1, `ghcr.io/oculus-desktop/os-image-base`** (`ensure-tier.sh`): the `fedora-tier` stage of the `Containerfile`. Published per channel (`latest`, `dev`, plus `<date>-<channel>`). It is rebuilt only when what would go into it changes. The `resolve` stage asks dnf what an upgrade plus `packages/*.list` would give on the Fedora base, without installing anything (`resolve-tier.py`). The fingerprint (label `org.oculus.tier1.intent`) is the version of every package in that answer and in the akmods images, the kernel, and the scripts and certificates that add files without a package. Editing the `Containerfile` does not change it; use `force_rebuild` after a change to tier 1's commands. After installing, `check-tier-versions.sh` fails the build if tier 1 holds a version that was not resolved.
- **Final image**: `FROM` tier 1, installs the `oculus-*` RPMs and copies `rootfs/`. Built with `--timestamp 1` and `dracut --reproducible`, so unchanged inputs give byte-identical layers.
- **NVIDIA kmod**: not built here any more; `nvidia/ci-select.sh` pins Universal Blue's `akmods-nvidia-open` image by digest.

## Rechunking

Tier 1 is rechunked (`rechunk.sh`, `rpm-ostree compose build-chunked-oci`) only when it rebuilds, following the previous tier as the layer plan: a Fedora update then re-ships only the packages that changed, not whole `dnf` layers. The final image is deliberately not rechunked: that would put the initramfs and `rootfs/` into one layer that any Oculus change rewrites (measured: 23% instead of 3%).

## Measuring and rollback

- Every dry run (`workflow_dispatch`, `publish=false`) pushes `:dev` and prints which layers differ from the previous `:dev` (`tools/layer-diff.py`); publishing runs print the same against `:latest`.
- `force_rebuild=true` rebuilds tier 1. To roll back, pin `FEDORA_TIER` to an earlier `os-image-base@sha256:...` or run with `force_rebuild`.
- Prune old `os-image-base` date tags occasionally.

The default Flatpak apps are not part of the image: `oculus-flatpak-preinstall` downloads them on first boot.
