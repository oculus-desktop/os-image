# CI: stable layers

Goal: an Oculus-only change should neither rebuild nor re-ship Fedora bytes. Measured on identical Fedora inputs: 3 of 141 layers, 0.13 GB of 4.16 GB, a ~4 minute build (it was 81% of layers, 3.6 GB, ~13 minutes).

## Tiers

- **Tier 1, `ghcr.io/oculus-desktop/os-image-base`** (`ensure-tier.sh`): the `fedora-tier` stage of the `Containerfile`. Published per channel (`latest`, `dev`, plus `<date>-<channel>`). Its intent fingerprint (label `org.oculus.tier1.intent`) covers the fedora-bootc digest, the tier-1 section of the `Containerfile`, the kernel, the NVIDIA driver, the digest of the Universal Blue akmods image and the nvidia scripts. When the fingerprint is unchanged the published image is asked what Fedora would change (`dnf upgrade --assumeno`): "Nothing to do" reuses it, a transaction rebuilds it, anything else fails the job rather than guessing.
- **Tier S, `os-image-flatpak-seed`** (`ensure-seed.sh`): only `/usr/lib/oculus/flatpak-seed`. Fingerprint: the seed stage, the tier-1 reference, the OCI index digests of the default apps and runtimes, and the preinstall files. Independent of the Oculus layers.
- **Final image**: `FROM` tier 1, installs the `oculus-*` RPMs, copies `rootfs/` and the seed. Built with `--timestamp 1` and `dracut --reproducible`, so unchanged inputs give byte-identical layers.
- **NVIDIA kmod**: not built here any more; `nvidia/ci-select.sh` pins Universal Blue's `akmods-nvidia-open` image by digest.

## Rechunking

Tier 1 is rechunked (`rechunk.sh`, `rpm-ostree compose build-chunked-oci`) only when it rebuilds, following the previous tier as the layer plan: a Fedora update then re-ships only the packages that changed, not whole `dnf` layers. The final image is deliberately not rechunked: that would put the seed, initramfs and `rootfs/` into one layer that any Oculus change rewrites (measured: 23% instead of 3%).

## Measuring and rollback

- Every dry run (`workflow_dispatch`, `publish=false`) pushes `:dev` and prints which layers differ from the previous `:dev` (`tools/layer-diff.py`); publishing runs print the same against `:latest`.
- `force_rebuild=true` rebuilds tier 1 and the seed. To roll back, pin `FEDORA_TIER` to an earlier `os-image-base@sha256:...` or run with `force_rebuild`.
- Prune old `os-image-base` / `os-image-flatpak-seed` date tags occasionally.
