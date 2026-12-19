/* SPDX-License-Identifier: GPL-3.0-or-later */
/* SPDX-FileCopyrightText: 2026 Oculus Desktop Project */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/btrfs.h>
#include <linux/btrfs_tree.h>
#include <linux/falloc.h>
#include <linux/fs.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/xattr.h>
#include <unistd.h>
#include "sys.h"

#define CHUNK (8 << 20)
/* The inode flags a user can set: secrm, unrm, compr, sync, immutable, append, nodump, noatime, nocomp, nocow */
#define FLAGS_KEPT (0x1 | 0x2 | 0x4 | 0x8 | 0x10 | 0x20 | 0x40 | 0x80 | 0x400 | 0x800000)

int hm_lstat (const char *path, HmStat *out) {
    struct stat st;
    if (lstat (path, &st) != 0)
        return errno;
    out->mode = st.st_mode;
    out->uid = st.st_uid;
    out->gid = st.st_gid;
    out->nlink = st.st_nlink;
    out->dev = st.st_dev;
    out->ino = st.st_ino;
    out->rdev = st.st_rdev;
    out->size = st.st_size;
    out->atime_ns = st.st_atim.tv_sec * G_GINT64_CONSTANT (1000000000) + st.st_atim.tv_nsec;
    out->mtime_ns = st.st_mtim.tv_sec * G_GINT64_CONSTANT (1000000000) + st.st_mtim.tv_nsec;
    return 0;
}

/* The pieces of a file's data, from the file system tree: FIEMAP cannot tell apart those of a compressed extent */
HmExtent *hm_extents (int fd, guint64 inode, int *error, int *result_length) {
    GArray *found = g_array_new (FALSE, FALSE, sizeof (HmExtent));
    struct btrfs_ioctl_search_args args;
    guint64 start = 0;

    *error = 0;
    for (;;) {
        memset (&args, 0, sizeof args);
        args.key.min_objectid = args.key.max_objectid = inode;
        args.key.min_offset = start;
        args.key.max_offset = G_MAXUINT64;
        args.key.max_transid = G_MAXUINT64;
        args.key.min_type = args.key.max_type = BTRFS_EXTENT_DATA_KEY;
        args.key.nr_items = 4096;
        if (ioctl (fd, BTRFS_IOC_TREE_SEARCH, &args) != 0) {
            *error = errno;
            break;
        }
        if (args.key.nr_items == 0)
            break;
        size_t position = 0;
        for (guint i = 0; i < args.key.nr_items; i++) {
            struct btrfs_ioctl_search_header header;
            memcpy (&header, args.buf + position, sizeof header);
            position += sizeof header;
            const char *item = args.buf + position;
            position += header.len;
            start = header.offset + 1;
            if (header.objectid != inode || header.type != BTRFS_EXTENT_DATA_KEY)
                continue;
            struct btrfs_file_extent_item extent;
            memset (&extent, 0, sizeof extent);
            memcpy (&extent, item, MIN (header.len, sizeof extent));
            HmExtent piece = { header.offset, 0, 0, 0 };
            if (extent.type == BTRFS_FILE_EXTENT_INLINE) {
                piece.length = GUINT64_FROM_LE (extent.ram_bytes);
            } else {
                piece.address = GUINT64_FROM_LE (extent.disk_bytenr);
                piece.inner = GUINT64_FROM_LE (extent.offset);
                piece.length = GUINT64_FROM_LE (extent.num_bytes);
                if (!piece.address || extent.type == BTRFS_FILE_EXTENT_PREALLOC)
                    continue;
            }
            g_array_append_val (found, piece);
        }
    }
    *result_length = found->len;
    return (HmExtent *) g_array_free (found, FALSE);
}

int hm_copy (int source, int target, gint64 offset, gint64 length) {
    size_t size = MIN (length, CHUNK);
    g_autofree char *buffer = g_malloc (size ? size : 1);
    gint64 start = offset, end = offset + length;

    while (offset < end) {
        ssize_t got = pread (source, buffer, MIN ((gint64) size, end - offset), offset);
        if (got < 0)
            return errno;
        if (got == 0)
            break;
        for (ssize_t written = 0; written < got;) {
            ssize_t put = pwrite (target, buffer + written, got - written, offset + written);
            if (put < 0)
                return errno;
            written += put;
        }
        offset += got;
    }
    // Start writing it out now, so the disk works while more is copied and the flush after a batch is short.
    // Only a hint: that flush is what makes the data safe, and reports any failure
    if (offset > start)
        sync_file_range (target, start, offset - start, SYNC_FILE_RANGE_WRITE);
    return 0;
}

int hm_clone (int target, int source, gint64 source_offset, gint64 length, gint64 target_offset) {
    struct file_clone_range range = { source, source_offset, length, target_offset };
    return ioctl (target, FICLONERANGE, &range) == 0 ? 0 : errno;
}

int hm_punch (int fd, gint64 length) {
    gint64 aligned = length / 4096 * 4096;
    if (!aligned)
        return 0;
    return fallocate (fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, 0, aligned) == 0 ? 0 : errno;
}

static int on_path (const char *path, int (*call) (int fd)) {
    int fd = open (path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return errno;
    int result = call (fd) == 0 ? 0 : errno;
    close (fd);
    return result;
}

static int trim_fd (int fd) {
    struct fstrim_range range = { 0, G_MAXUINT64, 0 };
    return ioctl (fd, FITRIM, &range);
}

int hm_sync_fs (const char *path) {
    return on_path (path, syncfs);
}

int hm_trim (const char *path) {
    int result = on_path (path, trim_fd);
    return result == EOPNOTSUPP || result == ENOTTY ? 0 : result;
}

int hm_free_space (const char *path, gint64 *available, gint64 *used) {
    struct statvfs info;
    if (statvfs (path, &info) != 0)
        return errno;
    *available = (gint64) info.f_bavail * info.f_frsize;
    *used = (gint64) (info.f_blocks - info.f_bfree) * info.f_frsize;
    return 0;
}

/* Only files and directories have flags: a socket cannot even be opened, and opening a device could act on it */
static int open_for_flags (const char *path) {
    struct stat st;
    if (lstat (path, &st) != 0 || !(S_ISREG (st.st_mode) || S_ISDIR (st.st_mode)))
        return -1;
    return open (path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
}

int hm_get_flags (const char *path) {
    int fd = open_for_flags (path);
    if (fd < 0)
        return 0;
    long value = 0;
    int result = ioctl (fd, FS_IOC_GETFLAGS, &value) == 0 ? (int) value & FLAGS_KEPT : 0;
    close (fd);
    return result;
}

int hm_set_flags (const char *path, int flags) {
    /* Btrfs refuses nocow (EINVAL) while a compression property is set, and everything created in a compressed home
     * inherits one */
    if ((flags & FS_NOCOW_FL) && lgetxattr (path, "btrfs.compression", NULL, 0) >= 0
        && lremovexattr (path, "btrfs.compression") != 0)
        return errno;
    int fd = open (path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0)
        return errno;
    long value = 0;
    int result = 0;
    if (ioctl (fd, FS_IOC_GETFLAGS, &value) != 0)
        result = errno;
    /* Inherited nocow has to be gone before compression can be asked for */
    if (!result && (value & FS_NOCOW_FL) && (flags & FS_COMPR_FL)) {
        value &= ~(long) FS_NOCOW_FL;
        if (ioctl (fd, FS_IOC_SETFLAGS, &value) != 0)
            result = errno;
    }
    if (!result) {
        value = (value & ~(long) FLAGS_KEPT) | flags;
        if (ioctl (fd, FS_IOC_SETFLAGS, &value) != 0)
            result = errno;
    }
    close (fd);
    return result;
}

char **hm_list_xattrs (const char *path, int *error) {
    GPtrArray *names = g_ptr_array_new ();
    *error = 0;
    ssize_t size = llistxattr (path, NULL, 0);
    if (size < 0)
        *error = errno;
    else if (size > 0) {
        g_autofree char *list = g_malloc (size);
        size = llistxattr (path, list, size);
        if (size < 0)
            *error = errno;
        for (ssize_t i = 0; i < size; i += strlen (list + i) + 1)
            g_ptr_array_add (names, g_strdup (list + i));
    }
    g_ptr_array_add (names, NULL);
    return (char **) g_ptr_array_free (names, FALSE);
}

guint8 *hm_get_xattr (const char *path, const char *name, int *error, int *result_length) {
    *error = 0;
    *result_length = 0;
    ssize_t size = lgetxattr (path, name, NULL, 0);
    if (size >= 0) {
        guint8 *data = g_malloc (size + 1);
        size = lgetxattr (path, name, data, size);
        if (size >= 0) {
            *result_length = size;
            return data;
        }
        g_free (data);
    }
    *error = errno;
    return NULL;
}

int hm_set_xattr (const char *path, const char *name, const guint8 *data, int length) {
    return lsetxattr (path, name, data, length, 0) == 0 ? 0 : errno;
}

int hm_set_times (const char *path, gint64 atime_ns, gint64 mtime_ns) {
    gint64 values[2] = { atime_ns, mtime_ns };
    struct timespec times[2];
    for (int i = 0; i < 2; i++) {
        times[i].tv_sec = values[i] / 1000000000;
        times[i].tv_nsec = values[i] % 1000000000;
        if (times[i].tv_nsec < 0) {
            times[i].tv_sec--;
            times[i].tv_nsec += 1000000000;
        }
    }
    return utimensat (AT_FDCWD, path, times, AT_SYMLINK_NOFOLLOW) == 0 ? 0 : errno;
}

/* Holds an exclusive lock until the process ends; -1 if another has it */
int hm_lock (const char *path) {
    int fd = open (path, O_WRONLY | O_CREAT | O_CLOEXEC, 0600);
    if (fd >= 0 && flock (fd, LOCK_EX | LOCK_NB) != 0) {
        close (fd);
        return -1;
    }
    return fd;
}
