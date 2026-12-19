#!/bin/bash
# Root, in a throwaway VM: moves a fixture home between two btrfs file systems, ending the mover after every few
# batches, and checks that nothing changed. Usage: home-move.sh MOVER [FIRST_MOVER]
# FIRST_MOVER, if given, is run once before and may fail: MOVER then has to resume what it left.
set -eu
mover=$(realpath "$1")
first=${2:-}
work=${WORK:-/var/tmp/home-move}
src=$work/mnt/home
dst=$work/dst
db=$work/journal.db

clean() {
    umount $work/mnt 2>/dev/null || true
    [ ! -d $dst/snap ] || btrfs property set -f -ts $dst/snap ro false
    chattr -R -f -i -a $work 2>/dev/null || true
    rm -rf $work
}

build() {
    clean
    mkdir -p $work/mnt
    truncate -s 3G $work/img
    mkfs.btrfs -q $work/img
    mount -o loop,compress=zstd:1 $work/img $work/mnt
    btrfs -q subvolume create $src
    btrfs -q subvolume create $dst
    # As the migrator makes it: everything created in it inherits the compression property, which nocow refuses
    btrfs property set $dst compression zstd
    cd $src
    mkdir -p docs/deep/er empty 'sp ace' many
    head -c 200M /dev/urandom > big
    (yes compressible || true) | head -c 100M > text
    cp --reflink=always big big.clone
    cp --reflink=always big part
    dd if=/dev/urandom of=part bs=1M count=5 seek=50 conv=notrunc status=none
    truncate -s 500M sparse
    echo end | dd of=sparse bs=1 seek=400000000 conv=notrunc status=none
    echo hi > docs/a
    ln docs/a docs/deep/b
    ln docs/a c
    ln -s docs/a link
    mkfifo docs/fifo
    echo x > "docs/deep/er/$(printf 'n\377')"
    setfattr -n user.note -v yes docs/a
    setfacl -m u:1234:r docs/a
    chown -R 65534:65534 docs
    chmod 700 docs/deep
    touch nocow && chattr +C nocow && head -c 30M /dev/urandom > nocow
    echo keep > fixed && chattr +i fixed
    echo linked > fixedlink && ln fixedlink fixedlink2 && chattr +i fixedlink
    mkdir locked && echo in > locked/file && chattr +i locked
    for i in $(seq 3000); do echo $i > empty/f$i; done
    for d in $(seq 200); do mkdir many/$d; head -c 3000 /dev/urandom > many/$d/f; done
    btrfs -q subvolume create sub
    head -c 40M /dev/urandom > sub/data
    cp --reflink=always sub/data fromsub
    btrfs -q subvolume snapshot -r sub snap
    mkdir mixed && head -c 3M /dev/urandom > mixed/older && chattr +C mixed
    head -c 3M /dev/urandom > mixed/newer && mkdir mixed/inner
    btrfs property set mixed/older compression zstd
    btrfs -q subvolume create nocowsub && chattr +C nocowsub && head -c 3M /dev/urandom > nocowsub/disk
    touch nocowfixed && chattr +C nocowfixed && echo keep > nocowfixed && chattr +i nocowfixed
    chcon -t container_file_t docs/a
    touch -d 2001-02-03 docs/deep docs big
    # Locked files with two names, far enough apart to land in different batches, one of them large
    echo first > a-locked && head -c 30M /dev/urandom > b-between && ln a-locked z-locked && chattr +i a-locked
    head -c 80M /dev/urandom > a-large && ln a-large z-large && chattr +i a-large
    echo appended > appendonly && chattr +a appendonly
    # A large file in thousands of pieces, as a disk image gets
    head -c 90M /dev/urandom > fragmented
    for i in $(seq 0 1400); do fallocate --punch-hole -o $((i * 65536)) -l 4096 fragmented; done
    echo identity > .identity
    mkdir .identity-blob && echo face > .identity-blob/avatar
    cd /
    sync
}

# Everything that must survive. The compression the copy inherits from the home's own setting is left aside
manifest() {
    cd "$1"
    find . -printf '%p|%y|%m|%U|%G|%T@|%l\n' | LC_ALL=C sort
    find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
    find . -type f -print0 | xargs -0 stat -c '%s %n' | LC_ALL=C sort
    find . -type f -links +1 -printf '%i %p\n' | LC_ALL=C sort -k2 | awk '{ if (!($1 in n)) n[$1] = $2; print "link", $2, n[$1] }'
    find . \( -type f -o -type d \) -print0 | xargs -0 lsattr -d | awk '{ f = $1; gsub(/[^Ciadm]/, "", f); print "flags", f, $2 }' | LC_ALL=C sort -k3
    getfattr -R -h -d -m - -e hex . | awk '/^# file:/ { file = $3; next } /./ && !/^btrfs.compression/ { print "attr", file, $0 }' | LC_ALL=C sort
    cd /
}

build
manifest $src > $work.before
shared_before=$(btrfs filesystem du -s --raw $src | tail -1 | awk '{ print $1, $2, $3 }')
if [ -n "$first" ]; then
    if $first --move $src $dst $db; then echo "the first mover did not stop" >&2; exit 1; fi
    echo "the first mover stopped, as expected"
fi
# One abrupt end at an exact point, if asked for, before anything else
if [ -n "${DIE:-}" ]; then
    status=0
    OCULUS_MOVE_DIE=$DIE $mover --move $src $dst $db 16 0 || status=$?
    [ $status = 9 ] && echo died >&2
    [ $status = 9 ] || [ $status = 0 ] || { echo "mover failed with $status at $DIE" >&2; exit 1; }
fi
kills=0
while true; do
    status=0
    $mover --move $src $dst $db 16 4 || status=$?
    [ $status != 0 ] || break
    [ $status = 9 ] || { echo "mover failed with $status" >&2; exit 1; }
    kills=$((kills + 1))
    [ $kills -lt 200 ] || exit 1
done
manifest $dst > $work.after
left=$(ls -A $src | tr '\n' ' ')
echo "interruptions $kills entries $(grep -c '|' $work.before) left in source: $left"
echo "total/exclusive/shared before $shared_before after $(btrfs filesystem du -s --raw $dst | tail -1 | awk '{ print $1, $2, $3 }')"
if ! diff $work.before $work.after > $work.diff; then head -20 $work.diff; echo DIFFERENT; exit 1; fi
[ "$left" = ".identity .identity-blob " ] || { echo "source not emptied"; exit 1; }
echo IDENTICAL
