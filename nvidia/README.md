# NVIDIA support

Oculus ships NVIDIA's **official open kernel modules** and userspace driver in the image. Nothing is installed at runtime
(`/usr` is read-only and host package changes are blocked).

| File | Purpose |
| --- | --- |
| `pin-kernel.sh` | Pins the image to exactly one kernel (`KERNEL_VERSION`); falls back to Koji for kernels no longer in the updates repo. |
| `build-modules.sh` | `nvidia-build` stage: builds the open modules with DKMS, signs them, wraps them in `oculus-nvidia-kmod.rpm` (provides `nvidia-kmod`). |
| `install-userspace.sh` | Final stage: installs that RPM and NVIDIA's userspace from the official repo (build-time only). |
| `lib.sh` | Repo selection: tries `fedora<N>`, then up to 3 earlier releases (NVIDIA lags new Fedora releases). |
| `latest-nvidia.py`, `ci-select.sh` | CI: newest driver, newest kernel that builds with it, kernel hold-back. |
| `gen-signing-key.sh` | One-time creation of the Secure Boot module-signing key. |

## Kernel / driver compatibility

`ci-select.sh` builds the `nvidia-build` target against candidate kernels newest to oldest and publishes with the first one
that works (the nightly run retries the newest each time). A held-back kernel opens a `kernel-holdback` issue. If no kernel
builds, CI fails and the previously published image stays `:latest`.

**Module cache.** The compiled modules (`/out` of `nvidia-build`) are cached as a small image
`ghcr.io/oculus-desktop/os-image-nvidia:<kernel>_<driver>_<signing cert or unsigned>_<scripts hash>_<ISO week>` and pulled instead of
recompiled when the key matches; the `NVIDIA_MODULES` build arg points the `Containerfile` at it. Changing the kernel, driver,
signing certificate or `build-modules.sh`/`lib.sh`/`pin-kernel.sh`, or a new ISO week, misses the cache and rebuilds. Pull
requests never read or write it from forks and fall back to building `nvidia-build` in place. The chosen versions are image labels
(`org.oculus.kernel.version`, `org.oculus.nvidia.version`) and `/usr/share/oculus/versions.json`. The live ISO reads the
same labels so it uses the identical kernel.

## Secure Boot

Modules are signed with a project key. One time: run `gen-signing-key.sh`, commit `oculus-module-signing.der`, store the
private key as the GitHub secret `MODULE_SIGNING_KEY`, and delete the file. Users enroll the public key once (MOK) through
System Settings; `oculus-nvidia-mok-check.service` re-checks every boot and when an NVIDIA GPU appears.
Without enrollment on a Secure Boot machine the NVIDIA module cannot load and `oculus-nvidia-gate` lets nouveau drive the
display instead.

## Local builds

```bash
podman build --build-arg ALLOW_UNSIGNED=1 -t oculus-os-image .   # unsigned modules: Secure Boot off only
```
