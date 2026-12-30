# NVIDIA support

Oculus ships **Universal Blue's prebuilt NVIDIA open kernel modules** (`ghcr.io/ublue-os/akmods-nvidia-open`, built for the
stock Fedora kernel and signed with their key, which Easy Anti-Cheat accepts) plus the matching userspace RPMs from the same
image. Nothing is built or installed at runtime (`/usr` is read-only and host package changes are blocked). See ADR 0014.

| File | Purpose |
| --- | --- |
| `pin-kernel.sh` | Pins the image to exactly one kernel: the one the kmod RPM was built for; falls back to Koji for kernels no longer in the updates repo. |
| `install-userspace.sh` | Final stage: installs the kmod and userspace RPMs from the akmods image and checks version, signer and signing key. |
| `sync-kernel-pkgs.sh` | Last tier 1 step: moves kernel-source packages that dependencies pulled in at Fedora's newest build onto the image kernel. |
| `lib.sh` | Reads the kernel from the kmod RPM; Koji fallback for kernel packages. |
| `ci-select.sh` | CI: resolves the akmods image (by digest), its driver and kernel, and whether Fedora's newest kernel is held back. |
| `frozen-driver` | The driver version Oculus Desktop stays on (see `ci-select.sh`). |
| `akmods-ublue.der` | Universal Blue's public module-signing certificate (for MOK enrollment). |
| `oculus-module-signing.der` | The **retired** Oculus certificate, shipped only so `oculus-nvidia-mok` can have it removed from the firmware. |

## Kernel / driver

The driver version and kernel come from `akmods-nvidia-open:main-<fedora>`. The `NVIDIA_AKMODS` build arg selects the image
(CI passes it by digest; the default is the moving tag). `KERNEL_VERSION` and `NVIDIA_VERSION` are optional assertions that the
build fails on when they differ. If Fedora has a newer kernel than the akmods, the image keeps the akmods' kernel and CI
opens a `kernel-holdback` issue until they catch up. The chosen versions are image labels (`org.oculus.kernel.version`,
`org.oculus.nvidia.version`) and `/usr/share/oculus/versions.json`. The live ISO reads the same labels so it uses the
identical kernel.

The kernel also needs a build of `ghcr.io/ublue-os/akmods` (the gaming hardware modules). Universal Blue builds the two
images separately, so when the newest NVIDIA kernel has none, CI takes the kernel of `akmods:main-<fedora>` and the NVIDIA
akmods tagged with it. It fails only when no kernel has both.

## Secure Boot

The modules are signed by Universal Blue (`ublue kernel`). Users enroll that public key once (MOK) through System Settings or
first-run setup, with Universal Blue's published password; `oculus-nvidia-mok-check.service` re-checks every boot and when an
NVIDIA GPU appears. On machines that enrolled the old Oculus key, the same service queues its removal together with the new key.
Without enrollment on a Secure Boot machine the NVIDIA module cannot load and `oculus-nvidia-gate` lets nouveau drive the
display instead.

## Local builds

```bash
podman build -t oculus-os-image .   # pulls the newest akmods-nvidia-open:main-<fedora> from ghcr.io
```

`pin-kernel.sh` pins every package built from the kernel source RPM (`kernel-tools`, `python3-perf`, ...), not only
the ones with modules, and fails when any is left on another version. The Containerfile repeats that check on the
final image, so a later `dnf install` cannot pull a newer one in.
