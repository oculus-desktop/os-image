#!/bin/bash
# Oculus Desktop: encrypt the installed system volume in place, when the Disks page asked for it with the
# oculus.encrypt kernel argument. Does nothing on any other boot.

check() {
    return 0
}

depends() {
    echo crypt systemd-ask-password tpm2-tss
    return 0
}

install() {
    inst_multiple cryptsetup btrfs resize2fs e2fsck wipefs grep blkid blockdev mount umount mktemp systemd-ask-password systemd-creds
    inst_simple "$moddir/oculus-encrypt-root" /usr/libexec/oculus-encrypt-root
    inst_simple "$moddir/oculus-encrypt-root.service" "$systemdsystemunitdir/oculus-encrypt-root.service"
    $SYSTEMCTL -q --root "$initdir" add-wants initrd.target oculus-encrypt-root.service
}
