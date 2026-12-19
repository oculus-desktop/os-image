#!/usr/bin/python3
"""Root, in a throwaway VM: moves a fixture home between two btrfs file systems, killing the mover after every
few batches, and checks that nothing changed. Usage: home-move.py LIBDIR"""
import hashlib, os, shutil, stat, subprocess, sys

sys.path.insert(0, sys.argv[1])
import home_move

WORK = "/var/tmp/home-move"
SRC, DST, DB = WORK + "/mnt/home", WORK + "/dst", WORK + "/journal.db"


def sh(command):
    return subprocess.run(command, shell=True, check=True, capture_output=True, text=True).stdout


def build():
    subprocess.run("umount %s/mnt 2>/dev/null" % WORK, shell=True)
    sh("chattr -R -i -a %s 2>/dev/null; rm -rf %s; mkdir -p %s/mnt" % (WORK, WORK, WORK))
    sh("truncate -s 3G {0}/img && mkfs.btrfs -q {0}/img && mount -o loop,compress=zstd:1 {0}/img {0}/mnt".format(WORK))
    sh("btrfs subvolume create %s && btrfs subvolume create %s" % (SRC, DST))
    # As the migrator makes it: everything created in it inherits the compression property, which nocow refuses
    sh("btrfs property set %s compression zstd" % DST)
    os.chdir(SRC)
    sh("mkdir -p docs/deep/er empty 'sp ace'; head -c 200M /dev/urandom > big; yes compressible | head -c 100M > text")
    sh("cp --reflink=always big big.clone; cp --reflink=always big part; dd if=/dev/urandom of=part bs=1M count=5 seek=50 conv=notrunc status=none")
    sh("truncate -s 500M sparse; echo end | dd of=sparse bs=1 seek=400000000 conv=notrunc status=none")
    sh("echo hi > docs/a; ln docs/a docs/deep/b; ln docs/a c; ln -s docs/a link; mkfifo docs/fifo; python3 -c 'import socket; socket.socket(socket.AF_UNIX).bind(chr(115)+chr(107))'; mv sk docs/sock; echo x > docs/deep/er/$(printf 'n\\377')")
    sh("setfattr -n user.note -v yes docs/a; setfacl -m u:1234:r docs/a; chown -R 65534:65534 docs; chmod 700 docs/deep")
    sh("touch nocow && chattr +C nocow && head -c 30M /dev/urandom > nocow; echo keep > fixed; chattr +i fixed")
    sh("for i in $(seq 3000); do echo $i > empty/f$i; done")
    sh("btrfs subvolume create sub && head -c 40M /dev/urandom > sub/data && cp --reflink=always sub/data fromsub")
    sh("btrfs subvolume snapshot -r sub snap; chcon -t container_file_t docs/a; touch -d 2001-02-03 docs/deep docs big")
    sh("echo identity > .identity; mkdir .identity-blob; echo face > .identity-blob/avatar")
    # nocow folders: a file born in one, a file older than the flag (still copy-on-write), a subfolder, a subvolume
    sh("mkdir mixed && head -c 3M /dev/urandom > mixed/older && chattr +C mixed && head -c 3M /dev/urandom > mixed/newer && mkdir mixed/inner")
    sh("btrfs property set mixed/older compression zstd")
    sh("btrfs subvolume create nocowsub && chattr +C nocowsub && head -c 3M /dev/urandom > nocowsub/disk")
    sh("touch nocowfixed && chattr +C nocowfixed && echo keep > nocowfixed && chattr +i nocowfixed")
    os.chdir("/")


def manifest(root):
    result, inodes = {}, {}
    for directory, names, files in os.walk(os.fsencode(root)):
        for name in [b"."] + names + files:
            path = os.path.normpath(os.path.join(directory, name))
            info = os.lstat(path)
            relative = os.path.relpath(path, os.fsencode(root))
            entry = [info.st_mode, info.st_uid, info.st_gid, info.st_mtime_ns,
                     sorted((n, os.getxattr(path, n, follow_symlinks=False)) for n in os.listxattr(path, follow_symlinks=False))]
            if stat.S_ISREG(info.st_mode):
                digest = hashlib.sha256()
                with open(path, "rb") as handle:
                    for block in iter(lambda: handle.read(1 << 20), b""):
                        digest.update(block)
                entry += [info.st_size, digest.hexdigest(), home_move.get_flags(path)]
                entry.append(inodes.setdefault((info.st_dev, info.st_ino), relative))
            elif stat.S_ISDIR(info.st_mode):
                entry.append(home_move.get_flags(path))
            elif stat.S_ISLNK(info.st_mode):
                entry.append(os.readlink(path))
            result[relative] = entry
    return result


build()
sh("sync")
before = manifest(SRC)
shared_before = sh("btrfs filesystem du -s --raw %s" % SRC).split()[-4:-1]
kills = 0
while True:
    child = os.fork()
    if child == 0:
        count = [0]
        def die():
            count[0] += 1
            if count[0] == 4:
                os._exit(9)
        home_move.Mover(SRC, DST, DB, batch_max=16 << 20, after_flush=die, keep=(".identity", ".identity-blob")).run()
        os._exit(0)
    code = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1])
    if code == 0:
        break
    assert code == 9, "mover failed with %s" % code
    kills += 1
    assert kills < 200

after = manifest(DST)


def inherited_aside(key):
    """The copy's entry without the compression it got from the home's own setting"""
    entry, old = after.get(key), before.get(key)
    if not entry or not old:
        return entry
    entry = list(entry)
    if not any(n == "btrfs.compression" for n, _ in old[4]):
        entry[4] = [x for x in entry[4] if x[0] != "btrfs.compression"]
    for index in (7, 5):
        if (index == 7 and stat.S_ISREG(entry[0])) or (index == 5 and stat.S_ISDIR(entry[0])):
            entry[index] = entry[index] & ~0x4 | old[index] & 0x4
    return entry


wrong = [k for k in set(before) | set(after) if before.get(k) != inherited_aside(k)]
for key in wrong[:8]:
    print("DIFF", key, before.get(key), after.get(key))
print("interruptions", kills, "entries", len(before), "differences", len(wrong), "left in source", sorted(os.listdir(SRC)))
sh("sync")
print("total/exclusive/shared before", shared_before, "after", sh("btrfs filesystem du -s --raw %s" % DST).split()[-4:-1])
print("subvolumes", sh("btrfs property get -ts %s/snap ro" % DST).strip(), os.lstat(DST + "/sub").st_ino)
sys.exit(1 if wrong or sorted(os.listdir(SRC)) != [".identity", ".identity-blob"] else 0)
