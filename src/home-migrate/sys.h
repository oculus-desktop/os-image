/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The kernel calls the home folder migration needs and Vala has no binding for. Errors are errno values. */
#pragma once
#include <glib.h>

typedef struct {
    guint32 mode, uid, gid, nlink;
    guint64 dev, ino, rdev;
    gint64 size, atime_ns, mtime_ns;
} HmStat;

typedef struct {
    guint64 offset, length, address, inner;
} HmExtent;

int hm_lstat (const char *path, HmStat *out);
HmExtent *hm_extents (int fd, guint64 inode, int *error, int *result_length);
int hm_copy (int source, int target, gint64 offset, gint64 length);
int hm_clone (int target, int source, gint64 source_offset, gint64 length, gint64 target_offset);
int hm_punch (int fd, gint64 length);
int hm_sync_fs (const char *path);
int hm_trim (const char *path);
int hm_free_space (const char *path, gint64 *available, gint64 *used);
int hm_get_flags (const char *path);
int hm_set_flags (const char *path, int flags);
char **hm_list_xattrs (const char *path, int *error);
guint8 *hm_get_xattr (const char *path, const char *name, int *error, int *result_length);
int hm_set_xattr (const char *path, const char *name, const guint8 *data, int length);
int hm_set_times (const char *path, gint64 atime_ns, gint64 mtime_ns);
int hm_lock (const char *path);
