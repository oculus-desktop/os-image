#!/bin/bash
# Oculus Desktop: make Plymouth's label plugin (LUKS/disk-unlock prompt text) use Inter.
# plymouth-populate-initrd links /usr/share/fonts/Plymouth.ttf to the system default font (Noto Sans);
# label-freetype ignores the theme's Font= key and always loads that path. Runs after 45plymouth.

check() {
    [ -e /usr/share/fonts/rsms-inter-fonts/Inter-Regular.ttf ]
}

depends() {
    echo plymouth
    return 0
}

install() {
    inst_simple /usr/share/fonts/rsms-inter-fonts/Inter-Regular.ttf
    mkdir -p "${initdir}/usr/share/fonts"
    ln -sf /usr/share/fonts/rsms-inter-fonts/Inter-Regular.ttf "${initdir}/usr/share/fonts/Plymouth.ttf"
    if [ -e /usr/share/fonts/rsms-inter-fonts/Inter-Bold.ttf ]; then
        inst_simple /usr/share/fonts/rsms-inter-fonts/Inter-Bold.ttf
        ln -sf /usr/share/fonts/rsms-inter-fonts/Inter-Bold.ttf "${initdir}/usr/share/fonts/Plymouth-bold.ttf"
    fi
}
