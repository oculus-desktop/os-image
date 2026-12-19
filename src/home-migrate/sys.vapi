[CCode (cheader_filename = "sys.h")]
namespace Sys {
    [CCode (cname = "HmStat", has_type_id = false, has_copy_function = false, has_destroy_function = false)]
    public struct Stat {
        uint32 mode;
        uint32 uid;
        uint32 gid;
        uint32 nlink;
        uint64 dev;
        uint64 ino;
        uint64 rdev;
        int64 size;
        int64 atime_ns;
        int64 mtime_ns;
    }

    [CCode (cname = "HmExtent", has_type_id = false, has_copy_function = false, has_destroy_function = false)]
    public struct Extent {
        uint64 offset;
        uint64 length;
        uint64 address;
        uint64 inner;
    }

    [CCode (cname = "hm_lstat")]
    public int lstat (string path, out Stat info);
    [CCode (cname = "hm_extents")]
    public Extent[] extents (int fd, uint64 inode, out int error);
    [CCode (cname = "hm_copy")]
    public int copy (int source, int target, int64 offset, int64 length);
    [CCode (cname = "hm_clone")]
    public int clone (int target, int source, int64 source_offset, int64 length, int64 target_offset);
    [CCode (cname = "hm_punch")]
    public int punch (int fd, int64 length);
    [CCode (cname = "hm_sync_fs")]
    public int sync_fs (string path);
    [CCode (cname = "hm_trim")]
    public int trim (string path);
    [CCode (cname = "hm_free_space")]
    public int free_space (string path, out int64 available, out int64 used);
    [CCode (cname = "hm_get_flags")]
    public int get_flags (string path);
    [CCode (cname = "hm_set_flags")]
    public int set_flags (string path, int flags);
    [CCode (cname = "hm_list_xattrs", array_length = false, array_null_terminated = true)]
    public string[] list_xattrs (string path, out int error);
    [CCode (cname = "hm_get_xattr")]
    public uint8[]? get_xattr (string path, string name, out int error);
    [CCode (cname = "hm_set_xattr")]
    public int set_xattr (string path, string name, [CCode (array_length_type = "int")] uint8[] data);
    [CCode (cname = "hm_set_times")]
    public int set_times (string path, int64 atime_ns, int64 mtime_ns);
    [CCode (cname = "hm_lock")]
    public int hold_lock (string path);
}
