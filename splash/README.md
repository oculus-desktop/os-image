# The upgrade image

The last image Oculus Desktop 27.0 updates to (orbylis/docs ADR 0059). It shows the upgrade screen
(`orbylis-upgrade`, from orbylis/orbylis-migrate), downloads Orbylis Desktop and the installed apps, and restarts.

    splash/build.sh -r <folder with the orbylis-migrate RPMs, while they are not published>

It lives on the branch `orbylis-upgrade-splash`. **Do not merge it into main until Orbylis Desktop is published and the
upgrade has been tried:** main publishes to every installed Oculus computer. Publishing needs the build workflow to
build `splash/Containerfile` in place of `Containerfile`, sign it with the same key and keep the same tags.

- `/etc` is the published Oculus image's, so switching on to Orbylis merges cleanly. Added to it: the signature
  policy entry and registry settings for `ghcr.io/orbylis/os-image`.
- The greetd drop-in in that `/etc` runs `/usr/libexec/oculus-greetd-config`; here that starts the upgrade screen.
- Kernel and initramfs: Oculus Desktop's own, so that `/boot` holds one copy for both and has room for Orbylis.
- NVIDIA: display driver and Universal Blue's signed modules. The display libraries link `libcuda`, so
  `nvidia-driver-cuda-libs` stays; the CUDA tools and cuBLAS do not.
