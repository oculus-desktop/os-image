# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
"""Move a btrfs directory tree to another btrfs file system in place: the source is emptied as the copy grows.

The source is a home inside a LUKS image that is a file on the destination volume, so there is room for only a
little more than one copy. Data is copied in batches: copy, syncfs, record in the journal, delete the source,
trim. After any interruption, running it again continues. Data shared between files (reflinks, snapshots) stays
shared, hard links, holes, extended attributes, owners, times, inode flags and nested subvolumes are kept.

Neither tree may be in use by anything else while this runs.
"""
import array
import errno
import fcntl
import json
import os
import shutil
import sqlite3
import stat
import struct
import subprocess

GIB = 1 << 30
MIB = 1 << 20
BATCH_MAX = GIB
BATCH_MIN = 16 * MIB
FREE_MIN = 256 * MIB

BTRFS_IOC_TREE_SEARCH = 0xD0009411
BTRFS_EXTENT_DATA_KEY = 108
BTRFS_SUBVOLUME_INODE = 256
FICLONERANGE = 0x4020940D
FITRIM = 0xC0185879
FS_IOC_GETFLAGS = 0x80086601
FS_IOC_SETFLAGS = 0x40086602
# The inode flags a user can set: secrm, unrm, compr, sync, immutable, append, nodump, noatime, nocomp, nocow
FLAGS_KEPT = 0x1 | 0x2 | 0x4 | 0x8 | 0x10 | 0x20 | 0x40 | 0x80 | 0x400 | 0x800000
FLAGS_LAST = 0x10 | 0x20  # once set, nothing else can be changed
NOCOW = 0x800000
COMPRESS = 0x4
EXTENT_INLINE, EXTENT_PREALLOC = 0, 2


class NoSpace(Exception):
    """The destination has too little room to go on. Nothing is lost; free some space and run again."""


def extents(descriptor, inode):
    """(file offset, length, disk address or 0, offset into that extent) for each piece of the file's data.

    From the file system tree, not FIEMAP, which cannot tell apart the pieces of a compressed extent.
    """
    start = 0
    while True:
        args = bytearray(4096)
        struct.pack_into("<7Q4I", args, 0, 0, inode, inode, start, 2**64 - 1, 0, 2**64 - 1,
                         BTRFS_EXTENT_DATA_KEY, BTRFS_EXTENT_DATA_KEY, 4096, 0)
        fcntl.ioctl(descriptor, BTRFS_IOC_TREE_SEARCH, args)
        count = struct.unpack_from("<I", args, 64)[0]
        if not count:
            return
        position = 104
        for _ in range(count):
            _, objectid, offset, kind, length = struct.unpack_from("<3Q2I", args, position)
            position += 32
            item = bytes(args[position:position + length])
            position += length
            start = offset + 1
            if objectid != inode or kind != BTRFS_EXTENT_DATA_KEY:
                continue
            ram_bytes = struct.unpack_from("<Q", item, 8)[0]
            form = item[20]
            if form == EXTENT_INLINE:
                yield offset, ram_bytes, 0, None
                continue
            address, _, inner, size = struct.unpack_from("<4Q", item, 21)
            if address and form != EXTENT_PREALLOC:
                yield offset, size, address, inner


def is_subvolume(info, parent):
    return info.st_ino == BTRFS_SUBVOLUME_INODE and info.st_dev != parent.st_dev


def get_flags(path):
    # Only files and directories have them: a socket cannot even be opened, and opening a device could act on it
    mode = os.lstat(path).st_mode
    if not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
        return 0
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        value = array.array("l", [0])
        fcntl.ioctl(descriptor, FS_IOC_GETFLAGS, value)
        return value[0] & FLAGS_KEPT
    except OSError:
        return 0
    finally:
        os.close(descriptor)


def set_flags(path, flags):
    # Btrfs refuses nocow (EINVAL) while a compression property is set, and everything created in a compressed
    # home inherits one
    if flags & NOCOW and "btrfs.compression" in os.listxattr(path, follow_symlinks=False):
        os.removexattr(path, "btrfs.compression", follow_symlinks=False)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        value = array.array("l", [0])
        fcntl.ioctl(descriptor, FS_IOC_GETFLAGS, value)
        if value[0] & NOCOW and flags & COMPRESS:
            # Inherited nocow has to be gone before compression can be asked for
            value[0] &= ~NOCOW
            fcntl.ioctl(descriptor, FS_IOC_SETFLAGS, value)
        value[0] = (value[0] & ~FLAGS_KEPT) | flags
        fcntl.ioctl(descriptor, FS_IOC_SETFLAGS, value)
    finally:
        os.close(descriptor)


def syncfs(path):
    subprocess.run(["sync", "--file-system", path], check=True)


def trim(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        fcntl.ioctl(descriptor, FITRIM, struct.pack("<3Q", 0, 2**64 - 1, 0))
    except OSError as error:
        if error.errno not in (errno.EOPNOTSUPP, errno.ENOTTY):
            raise
    finally:
        os.close(descriptor)


class Mover:
    def __init__(self, source, target, journal, progress=None, batch_max=BATCH_MAX, after_flush=None, keep=()):
        self.source, self.target = os.path.abspath(source), os.path.abspath(target)
        self.progress = progress or (lambda done, total: None)
        self.batch_max = batch_max
        # Top level names that are copied but also left in the source, which needs them until the very end
        self.keep = {os.fsencode(name) for name in keep}
        self.after_flush = after_flush or (lambda: None)
        self.db = sqlite3.connect(journal)
        self.db.executescript("""
            PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS extent (address INTEGER, inner INTEGER, length INTEGER, path BLOB, offset INTEGER);
            CREATE INDEX IF NOT EXISTS extent_address ON extent (address, inner);
            CREATE TABLE IF NOT EXISTS link (volume INTEGER, inode INTEGER, path BLOB, PRIMARY KEY (volume, inode));
            CREATE TABLE IF NOT EXISTS meta (path BLOB PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS copied (path BLOB PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS partial (path BLOB PRIMARY KEY, offset INTEGER);
            CREATE TABLE IF NOT EXISTS total (name TEXT PRIMARY KEY, bytes INTEGER);
        """)
        self.pending = []  # sources to delete after the next flush, in order: (kind, relative path)
        self.pending_bytes = 0
        self.done = self._total("done") or 0

    def _total(self, name):
        row = self.db.execute("SELECT bytes FROM total WHERE name=?", (name,)).fetchone()
        return row[0] if row else None

    def _set_total(self, name, value):
        self.db.execute("INSERT OR REPLACE INTO total VALUES (?, ?)", (name, value))

    def path(self, root, relative):
        return os.path.join(os.fsencode(root), relative) if relative else os.fsencode(root)

    # -- batches -------------------------------------------------------------------------------------------------

    def batch_size(self):
        free = os.statvfs(self.target)
        available = free.f_bavail * free.f_frsize
        if available < FREE_MIN:
            raise NoSpace("%d MiB free" % (available // MIB))
        return max(BATCH_MIN, min(self.batch_max, available // 4))

    def flush(self):
        """Makes the copy durable, records it, then gives the source's space back."""
        syncfs(self.target)
        self.db.executemany("INSERT OR IGNORE INTO copied VALUES (?)", [(path,) for _, path in self.pending])
        self._set_total("done", self.done)
        self.db.commit()
        self.after_flush()
        self.release()
        self.progress(self.done, self.total)

    def release(self):
        for kind, relative in self.pending:
            self.remove_source(kind, relative)
        self.pending = []
        self.pending_bytes = 0
        syncfs(self.source)
        trim(self.source)

    def remove_source(self, kind, relative):
        source = self.path(self.source, relative)
        if not os.path.lexists(source):
            return
        if kind == "subvolume":
            subprocess.run(["btrfs", "subvolume", "delete", source], check=True, capture_output=True)
        elif kind == "directory":
            os.rmdir(source)
        else:
            flags = 0 if os.path.islink(source) else get_flags(source)
            if flags & FLAGS_LAST:
                set_flags(source, flags & ~FLAGS_LAST)
            os.unlink(source)

    # -- metadata ------------------------------------------------------------------------------------------------

    def snapshot_metadata(self, relative, info):
        """What the source looked like before anything was taken out of it. Remembered, because emptying a directory
        changes its times and an interrupted run comes back to it."""
        row = self.db.execute("SELECT value FROM meta WHERE path=?", (relative,)).fetchone()
        if row:
            return json.loads(row[0])
        source = self.path(self.source, relative)
        attributes = {}
        for name in os.listxattr(source, follow_symlinks=False):
            attributes[name] = os.getxattr(source, name, follow_symlinks=False).hex()
        value = {
            "mode": stat.S_IMODE(info.st_mode), "uid": info.st_uid, "gid": info.st_gid,
            "times": [info.st_atime_ns, info.st_mtime_ns], "attributes": attributes,
            "flags": 0 if stat.S_ISLNK(info.st_mode) or not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode))
            else get_flags(source),
        }
        if stat.S_ISDIR(info.st_mode) and info.st_ino == BTRFS_SUBVOLUME_INODE:
            listed = subprocess.run(["btrfs", "property", "get", "-ts", source, "ro"], capture_output=True, text=True)
            value["readonly"] = "ro=true" in listed.stdout
        self.db.execute("INSERT INTO meta VALUES (?, ?)", (relative, json.dumps(value)))
        return value

    def prepare(self, path, flags):
        """Gives a new, still empty file or directory the source's flags: nocow only takes effect then"""
        flags &= ~FLAGS_LAST
        # Also when the source has none, if nocow came from the parent: such a file cannot take a compression property
        if flags or get_flags(path) & NOCOW:
            set_flags(path, flags)

    def apply_metadata(self, relative, value):
        target = self.path(self.target, relative)
        os.chown(target, value["uid"], value["gid"], follow_symlinks=False)
        if not os.path.islink(target):
            os.chmod(target, value["mode"])
        for name, data in value["attributes"].items():
            os.setxattr(target, name, bytes.fromhex(data), follow_symlinks=False)
        os.utime(target, ns=tuple(value["times"]), follow_symlinks=False)
        if value["flags"]:
            set_flags(target, value["flags"])

    # -- files ---------------------------------------------------------------------------------------------------

    def shared(self, address, inner, length):
        """A recorded copy covering the start of this piece: (target path, offset there, usable length)"""
        row = self.db.execute(
            "SELECT inner, length, path, offset FROM extent WHERE address=? AND inner<=? AND inner+length>? "
            "ORDER BY inner DESC LIMIT 1", (address, inner, inner)).fetchone()
        if not row:
            return None
        found, size, path, offset = row
        skip = inner - found
        return path, offset + skip, min(length, size - skip)

    def copy_piece(self, source, target, relative, offset, length, address, inner):
        """Copies or clones up to `length` bytes and returns how many were dealt with."""
        if address:
            match = self.shared(address, inner, length)
            if match:
                path, there, usable = match
                try:
                    other = os.open(self.path(self.target, path), os.O_RDONLY | os.O_NOFOLLOW)
                    try:
                        fcntl.ioctl(target, FICLONERANGE, struct.pack("<qQQQ", other, there, usable, offset))
                        return usable
                    finally:
                        os.close(other)
                except OSError as error:
                    # An unaligned tail, a nocow mismatch, or the other copy since removed: write the data instead
                    if error.errno not in (errno.EINVAL, errno.ENOENT, errno.EOPNOTSUPP, errno.EXDEV):
                        raise
        position, end = offset, offset + length
        while position < end:
            data = os.pread(source, min(8 * MIB, end - position), position)
            if not data:
                break
            view = memoryview(data)
            written = 0
            while written < len(data):
                written += os.pwrite(target, view[written:], position + written)
            position += len(data)
        if address:
            self.db.execute("INSERT INTO extent VALUES (?, ?, ?, ?, ?)", (address, inner, length, relative, offset))
        return length

    def move_file(self, relative, info):
        source_path, target_path = self.path(self.source, relative), self.path(self.target, relative)
        value = self.snapshot_metadata(relative, info)
        row = self.db.execute("SELECT offset FROM partial WHERE path=?", (relative,)).fetchone()
        start = row[0] if row else 0
        if not row:
            if os.path.lexists(target_path):
                self.remove_target(target_path)
            descriptor = os.open(target_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            os.close(descriptor)
            self.prepare(target_path, value["flags"])
        else:
            self.unlock(target_path)
        # Its flags are remembered; lifted here so that it can be punched and deleted
        self.unlock(source_path)
        source = os.open(source_path, os.O_RDWR | os.O_NOFOLLOW)
        target = os.open(target_path, os.O_RDWR | os.O_NOFOLLOW)
        try:
            os.ftruncate(target, info.st_size)
            for offset, length, address, inner in list(extents(source, info.st_ino)):
                end = min(offset + length, info.st_size)
                if end <= start:
                    continue
                if offset < start:
                    inner = None if inner is None else inner + start - offset
                    offset = start
                while offset < end:
                    room = self.batch_size()
                    if self.pending_bytes >= room:
                        self.flush()
                        continue
                    piece = min(end - offset, room - self.pending_bytes)
                    piece = max(4096, piece // 4096 * 4096) if piece < end - offset else piece
                    handled = self.copy_piece(source, target, relative, offset, piece, address, inner)
                    offset += handled
                    inner = None if inner is None else inner + handled
                    self.pending_bytes += handled
                    self.done += handled
                    if self.pending_bytes >= room:
                        # A large file: give back what has been copied of it
                        os.fsync(target)
                        self.db.execute("INSERT OR REPLACE INTO partial VALUES (?, ?)", (relative, offset))
                        self.flush()
                        self.punch(source, offset)
                        syncfs(self.source)
                        trim(self.source)
        finally:
            os.close(source)
            os.close(target)
        self.apply_metadata(relative, value)
        if info.st_nlink > 1:
            self.db.execute("INSERT OR REPLACE INTO link VALUES (?, ?, ?)", (info.st_dev, info.st_ino, relative))
        self.pending.append(("file", relative))

    def punch(self, descriptor, length):
        aligned = length // 4096 * 4096
        if aligned:
            subprocess.run(["fallocate", "--punch-hole", "--offset", "0", "--length", str(aligned),
                            "/proc/self/fd/%d" % descriptor], check=True, pass_fds=(descriptor,))

    def unlock(self, path):
        """Lifts immutable and append-only from something an interrupted run had already finished"""
        flags = get_flags(path)
        if flags & FLAGS_LAST:
            set_flags(path, flags & ~FLAGS_LAST)

    def remove_target(self, path):
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path)
        else:
            flags = 0 if os.path.islink(path) else get_flags(path)
            if flags & FLAGS_LAST:
                set_flags(path, flags & ~FLAGS_LAST)
            os.unlink(path)

    # -- the tree ------------------------------------------------------------------------------------------------

    def is_copied(self, relative):
        return self.db.execute("SELECT 1 FROM copied WHERE path=?", (relative,)).fetchone() is not None

    def move_entry(self, relative, info, parent):
        source, target = self.path(self.source, relative), self.path(self.target, relative)
        if stat.S_ISDIR(info.st_mode):
            return self.move_directory(relative, info, parent)
        if self.is_copied(relative):
            self.pending.append(("file", relative))
            return
        # Looked up whatever the link count says now: the last name left of a hard linked file has a count of one
        row = self.db.execute("SELECT path FROM link WHERE volume=? AND inode=?",
                              (info.st_dev, info.st_ino)).fetchone()
        if row and row[0] != relative:
            if os.path.lexists(target):
                self.remove_target(target)
            os.link(self.path(self.target, row[0]), target, follow_symlinks=False)
            self.pending.append(("file", relative))
            return
        if stat.S_ISREG(info.st_mode):
            return self.move_file(relative, info)

        value = self.snapshot_metadata(relative, info)
        if os.path.lexists(target):
            self.remove_target(target)
        if stat.S_ISLNK(info.st_mode):
            os.symlink(os.readlink(source), target)
        else:
            os.mknod(target, info.st_mode, info.st_rdev)
        self.apply_metadata(relative, value)
        if info.st_nlink > 1:
            self.db.execute("INSERT OR REPLACE INTO link VALUES (?, ?, ?)", (info.st_dev, info.st_ino, relative))
        self.pending.append(("file", relative))

    def move_directory(self, relative, info, parent):
        source, target = self.path(self.source, relative), self.path(self.target, relative)
        subvolume = parent is not None and is_subvolume(info, parent)
        if self.is_copied(relative):
            # Everything in it was copied before it was marked: only the source is left to remove
            if not os.listdir(source):
                self.pending.append(("subvolume" if subvolume else "directory", relative))
                return
        value = self.snapshot_metadata(relative, info)
        if parent is not None and os.path.isdir(target):
            self.unlock(target)
        if parent is not None and not os.path.isdir(target):
            if subvolume:
                subprocess.run(["btrfs", "subvolume", "create", target], check=True, capture_output=True)
            else:
                os.mkdir(target, 0o700)
            self.prepare(target, value["flags"])
        if value.get("readonly"):
            subprocess.run(["btrfs", "property", "set", "-f", "-ts", source, "ro", "false"], check=True)
        if value["flags"] & FLAGS_LAST:
            set_flags(source, value["flags"] & ~FLAGS_LAST)

        with os.scandir(source) as listing:
            names = sorted(entry.name for entry in listing)
        for name in names:
            if parent is None and name in self.keep:
                continue
            child = os.path.join(relative, name) if relative else name
            path = self.path(self.source, child)
            if os.path.lexists(path):
                try:
                    self.move_entry(child, os.lstat(path), info)
                except OSError as error:
                    # Say which file it was; an inner directory has already said so
                    if not getattr(error, "moving", None):
                        error.moving = os.fsdecode(child)
                    raise
                if len(self.pending) >= 2000:
                    self.flush()

        if parent is None:
            return
        self.apply_metadata(relative, value)
        if value.get("readonly"):
            subprocess.run(["btrfs", "property", "set", "-ts", target, "ro", "true"], check=True)
        self.pending.append(("subvolume" if subvolume else "directory", relative))

    def run(self):
        """Empties the source into the target, which must exist. The two top directories are left in place, the
        target with the source's owner, mode, attributes and times."""
        syncfs(self.source)
        # Deleting what was recorded as copied finishes an interrupted batch
        self.total = self._total("total")
        if self.total is None:
            used = os.statvfs(self.source)
            self.total = (used.f_blocks - used.f_bfree) * used.f_frsize
            self._set_total("total", self.total)
        info = os.lstat(self.source)
        value = self.snapshot_metadata(b"", info)
        self.db.commit()
        self.progress(self.done, self.total)
        self.move_directory(b"", info, None)
        self.flush()
        for name in sorted(self.keep):
            kept = self.path(self.source, name)
            if os.path.lexists(kept):
                copy = self.path(self.target, name)
                if os.path.lexists(copy):
                    self.remove_target(copy)
                subprocess.run(["cp", "-a", "--reflink=never", kept, copy], check=True)
        self.apply_metadata(b"", value)
        syncfs(self.target)
