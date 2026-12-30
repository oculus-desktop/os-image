# The upgrade image

The last image Oculus Desktop 27.0 updates to (orbylis/docs ADR 0059). It shows the upgrade screen
(`orbylis-upgrade`, from orbylis/orbylis-migrate), downloads Orbylis Desktop and the installed apps, and restarts.

    splash/build.sh -r <folder with the orbylis-migrate RPMs, while they are not published>

It lives on the branch `orbylis-upgrade-splash`. **Do not merge it into main until Orbylis Desktop is published and the
upgrade has been tried:** main publishes to every installed Oculus computer.

## Publishing

On this branch `.github/workflows/build-and-push.yml` builds this image instead of the desktop. It only runs when
started by hand, and publishes only when asked to:

    gh workflow run build-and-push.yml -R oculus-desktop/os-image --ref orbylis-upgrade-splash            # dry run
    gh workflow run build-and-push.yml -R oculus-desktop/os-image --ref orbylis-upgrade-splash -f publish=true

It refuses to publish until:

- the Orbylis OS image is published and signed, with `orbylis-migrate` (release 19 or later), `orbylis-upgrade` and a login screen that shows
  the move in it, and the Orbylis Flatpak remote has the NVIDIA extensions for its driver (`ci/check-order.sh`);
- main no longer builds by itself (no `push`, `schedule` or `repository_dispatch` trigger), which would take the release
  tags back from the upgrade image (`ci/check-main.sh`).

It signs with the same keys as main and moves `latest` and the release tag (`27.0`). It does not tell the installer to
build an ISO.

- `/etc` is the published Oculus image's, so switching on to Orbylis merges cleanly. Added to it: the signature
  policy entry and registry settings for `ghcr.io/orbylis/os-image`.
- The greetd drop-in in that `/etc` runs `/usr/libexec/oculus-greetd-config`; here that starts the upgrade screen.
- Kernel and initramfs: Oculus Desktop's own, so that `/boot` holds one copy for both and has room for Orbylis.
- NVIDIA: display driver and Universal Blue's signed modules. The display libraries link `libcuda`, so
  `nvidia-driver-cuda-libs` stays; the CUDA tools and cuBLAS do not.
