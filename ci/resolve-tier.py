#!/usr/bin/python3
"""Work out what tier 1 (the Fedora and NVIDIA part of the image) will hold, without downloading or installing it.

Runs on the plain fedora-bootc image with the Oculus repo configured. Writes to --out:
  install    Fedora package names tier 1 installs: packages/fedora.list and what the Oculus packages pull in
  versions   name-epoch:version-release.arch of every package tier 1 will contain

Kernel packages are left out: they are pinned to the kernel of the akmods (nvidia/pin-kernel.sh).
"""
import argparse
import glob
import os
import re
import sys

import libdnf5

OCULUS_REPO = "oculus-pantheon"
CISCO_REPO = "fedora-cisco-openh264"
# Ours: never installed by tier 1, though some also exist in Fedora
NOT_TIER1 = re.compile(r"^(oculus-|libghostty-|git-credential-manager$|gpg-pubkey|myna|llama-cpp|stable-diffusion-cpp|"
                       r"acestep-cpp|cuda-cudart|libcublas|ctranslate2|python3-(ctranslate2|faster-whisper|av|openvino-genai)$|"
                       r"openvino-(genai|tokenizers))")
NVIDIA_USERSPACE = ("nvidia-driver", "nvidia-driver-libs", "nvidia-driver-common", "nvidia-driver-cuda",
                    "nvidia-driver-cuda-libs", "nvidia-kmod-common", "nvidia-persistenced", "nvidia-modprobe")
# What nvidia/install-userspace.sh takes from repos
NVIDIA_REPO_PACKAGES = ("nvidia-driver-selinux", "libva-nvidia-driver", "libcublas")


def names_in(path):
    with open(path) as f:
        return [line.strip() for line in f if line.strip() and not line.startswith("#")]


def akmods_rpms(nvidia, drivers):
    """The RPMs nvidia/install-userspace.sh and drivers/install.sh install from the akmods images."""
    found = glob.glob(f"{nvidia}/kmods/kmod-nvidia-*.rpm")
    for name in NVIDIA_USERSPACE:
        found += [p for p in glob.glob(f"{nvidia}/nvidia/{name}-[0-9]*.rpm") if p.endswith((".x86_64.rpm", ".noarch.rpm"))]
    for module in ("openrazer", "v4l2loopback", "xone", "xpadneo"):
        found += glob.glob(f"{drivers}/kmods/kmod-{module}-*.rpm")
    for pattern in ("openrazer-*.noarch.rpm", "v4l2loopback-[0-9]*.x86_64.rpm", "xone-kmod-common-*.rpm",
                    "xpadneo-kmod-common-*.rpm"):
        found += glob.glob(f"{drivers}/common/{pattern}")
    if not found:
        sys.exit("resolve-tier: no akmods RPMs found")
    return sorted(found)


def repo_requirements(rpms):
    """What the RPMs need from repos. The kernel modules are not asked: their kernel may be older than any repo's."""
    base = libdnf5.base.Base()
    base.load_config()
    base.setup()
    sack = base.get_repo_sack()
    sack.add_cmdline_packages(libdnf5.common.VectorString(list(rpms)))
    sack.load_repos()
    local = libdnf5.rpm.PackageQuery(base)
    local.filter_repo_id(["@commandline"])
    needed = {str(dep) for package in local for dep in package.get_requires()}
    ignore = ("rpmlib(", "(", "kernel", "nvidia-kmod")
    return sorted(dep for dep in needed if not dep.startswith(ignore))


def resolve(install, *, oculus, optional=(), weak_deps=True):
    """Upgrade everything and install `install`; returns (packages installed afterwards, names newly installed)."""
    base = libdnf5.base.Base()
    base.load_config()
    base.get_config().install_weak_deps = weak_deps
    base.setup()
    sack = base.get_repo_sack()
    sack.create_repos_from_system_configuration()
    query = libdnf5.repo.RepoQuery(base)
    for repo in query:
        if repo.get_id() == CISCO_REPO:
            repo.enable()
        elif repo.get_id() == OCULUS_REPO:
            if oculus is False:
                repo.disable()
            elif oculus is not True:
                repo.get_config().includepkgs = list(oculus)
    sack.load_repos()

    goal = libdnf5.base.Goal(base)
    goal.add_rpm_upgrade()
    for name in install:
        goal.add_rpm_install(name)
    for dep in optional:
        # Skipped when no repo has it: it is one of the other akmods RPMs
        provider = libdnf5.rpm.PackageQuery(base)
        provider.filter_provides([dep])
        if not provider.empty():
            goal.add_rpm_install(dep)
    transaction = goal.resolve()
    if transaction.get_problems() != libdnf5.base.GoalProblem_NO_PROBLEM:
        sys.exit("resolve-tier: " + "\n".join(transaction.get_resolve_logs_as_strings()))

    installed = libdnf5.rpm.PackageQuery(base)
    installed.filter_installed()
    after = {p.get_full_nevra(): p.get_name() for p in installed}
    before = set(after.values())
    new = set()
    for item in transaction.get_transaction_packages():
        package = item.get_package()
        action = item.get_action()
        if libdnf5.transaction.transaction_item_action_is_inbound(action):
            after[package.get_full_nevra()] = package.get_name()
            if package.get_name() not in before:
                new.add(package.get_name())
        elif libdnf5.transaction.transaction_item_action_is_outbound(action):
            after.pop(package.get_full_nevra(), None)
    return after, new


def kernel_package(nevra, name):
    return name.startswith("kernel") or name in ("python3-perf", "gpg-pubkey")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--fedora", required=True)
    parser.add_argument("--oculus", required=True)
    parser.add_argument("--nvidia-rpms", required=True)
    parser.add_argument("--driver-rpms", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    fedora, ours = names_in(args.fedora), names_in(args.oculus)

    # 1. With our repo: only to learn which Fedora packages ours need
    _, pulled = resolve(fedora + ours, oculus=True)
    install = sorted(set(fedora) | {n for n in pulled if not NOT_TIER1.match(n)})
    # 2. From Fedora alone: the versions tier 1 gets
    tier, _ = resolve(install, oculus=False)
    # 3. The same with what the NVIDIA step takes from repos, without weak dependencies like its script
    rpms = akmods_rpms(args.nvidia_rpms, args.driver_rpms)
    userspace = [p for p in rpms if p.startswith(f"{args.nvidia_rpms}/nvidia/")]
    hardware, _ = resolve(install + list(NVIDIA_REPO_PACKAGES), oculus=("nvidia-driver-selinux", "libcublas"),
                          optional=repo_requirements(userspace), weak_deps=False)

    versions = sorted({nevra for packages in (tier, hardware) for nevra, name in packages.items()
                       if not kernel_package(nevra, name)} | {re.sub(r"-[0-9][^-]*-[^-]*\.fc[0-9]+\.[^-]*(?=-)|(?<=-)[0-9]+:", "", os.path.basename(p)) for p in rpms})
    os.makedirs(args.out, exist_ok=True)
    for name, lines in (("install", install), ("versions", versions)):
        with open(f"{args.out}/{name}", "w") as f:
            f.write("\n".join(lines) + "\n")
    print(f"resolve-tier: {len(install)} names to install, {len(versions)} packages", file=sys.stderr)


if __name__ == "__main__":
    main()
