// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Oculus Desktop Project
//
// Move a btrfs directory tree to another btrfs file system in place: the source is emptied as the copy grows.
//
// The source is a home inside a LUKS image that is a file on the destination volume, so there is room for only a little
// more than one copy. Data is copied in batches: copy, syncfs, record in the journal, delete the source. After any
// interruption, running it again continues. Data shared between files (reflinks, snapshots) stays shared, hard links,
// holes, extended attributes, owners, times, inode flags and nested subvolumes are kept.
//
// Reading and copying run on many threads. Only the calling thread touches the journal, and nothing is deleted before
// every copy of the batch is on disk and recorded. Neither tree may be in use by anything else while this runs.

public errordomain MoveError {
    FAILED,
    // The destination has too little room to go on. Nothing is lost; free some space and run again
    NO_SPACE
}

namespace Move {
    const int64 MIB = 1 << 20;
    const int64 BATCH_MAX = 1024 * MIB;
    const int64 BATCH_MIN = 16 * MIB;
    const int64 FREE_MIN = 256 * MIB;
    const int64 TRIM_MAX = 32 * 1024 * MIB;
    const int64 LARGE = 64 * MIB;
    const int64 CHUNK = 8 * MIB;
    const int BATCH_ENTRIES = 4000;
    const uint FLAGS_LAST = 0x10 | 0x20;  // immutable and append: once set, nothing else can be changed
    const uint NOCOW = 0x800000;

    void check (int error, string what) throws MoveError {
        if (error == 0)
            return;
        if (error == Posix.ENOSPC)
            throw new MoveError.NO_SPACE ("%s: %s".printf (what, Posix.strerror (error)));
        throw new MoveError.FAILED ("%s: %s".printf (what, Posix.strerror (error)));
    }

    void command (string[] argv) throws MoveError {
        try {
            string output, errors;
            int status;
            Process.spawn_sync (null, argv, null, SpawnFlags.SEARCH_PATH, null, out output, out errors, out status);
            Process.check_wait_status (status);
        } catch (Error e) {
            throw new MoveError.FAILED ("%s: %s".printf (string.joinv (" ", argv), e.message));
        }
    }

    // For tests: with OCULUS_MOVE_DIE=POINT:N the process ends abruptly the Nth time it reaches that point, each a
    // place where something has changed that is not recorded yet
    string? die_point = null;
    int die_left = 0;

    void arm () {
        var wanted = Environment.get_variable ("OCULUS_MOVE_DIE");
        if (wanted != null && ":" in wanted) {
            die_point = wanted.split (":")[0];
            die_left = int.parse (wanted.split (":")[1]);
        }
    }

    void point (string name) {
        if (die_point == name && AtomicInt.dec_and_test (ref die_left))
            Posix._exit (9);
    }

    // With OCULUS_MOVE_STATS set, where the time went is printed at the end
    class Stats {
        string[] names = {};
        int64[] spent = {};
        int64 since = get_monotonic_time ();

        // The time since the last call was spent on `name`
        public void note (string name) {
            var now = get_monotonic_time ();
            int i = 0;
            while (i < names.length && names[i] != name)
                i++;
            if (i == names.length) {
                names += name;
                spent += 0;
            }
            spent[i] += now - since;
            since = now;
        }

        public void print () {
            for (int i = 0; i < names.length; i++)
                printerr ("  %-10s %7.2f s\n", names[i], spent[i] / 1e6);
        }
    }

    delegate void Work (int index) throws MoveError;

    // Runs work (0 .. count - 1) on several threads and waits for all of it; the first error is thrown
    void parallel (int count, int threads, Work work) throws MoveError {
        if (count < 2 || threads < 2) {
            for (int i = 0; i < count; i++)
                work (i);
            return;
        }
        int next = 0;
        Error? failed = null;
        var lock_ = Mutex ();
        var running = new GenericArray<Thread<bool>> ();
        for (int t = 0; t < int.min (threads, count); t++) {
            running.add (new Thread<bool> ("move", () => {
                while (true) {
                    int i = AtomicInt.add (ref next, 1);
                    if (i >= count)
                        break;
                    try {
                        work (i);
                    } catch (MoveError e) {
                        lock_.lock ();
                        if (failed == null)
                            failed = e;
                        lock_.unlock ();
                        AtomicInt.set (ref next, count);
                    }
                }
                return true;
            }));
        }
        for (int t = 0; t < running.length; t++)
            running[t].join ();
        if (failed != null) {
            if (failed is MoveError.NO_SPACE)
                throw new MoveError.NO_SPACE (failed.message);
            throw new MoveError.FAILED (failed.message);
        }
    }

    // What the source looked like before anything was taken out of it
    class Metadata {
        public uint mode;
        public uint uid;
        public uint gid;
        public int64 atime_ns;
        public int64 mtime_ns;
        public uint flags;
        public bool @readonly;
        public string[] names = {};
        public GenericArray<Bytes> values = new GenericArray<Bytes> ();

        public static Metadata read (string path, Sys.Stat info) throws MoveError {
            var value = new Metadata ();
            value.mode = info.mode & 07777;
            value.uid = info.uid;
            value.gid = info.gid;
            value.atime_ns = info.atime_ns;
            value.mtime_ns = info.mtime_ns;
            value.flags = Posix.S_ISREG (info.mode) || Posix.S_ISDIR (info.mode) ? Sys.get_flags (path) : 0;
            int error;
            var names = Sys.list_xattrs (path, out error);
            check (error, path);
            foreach (unowned string name in names) {
                var data = Sys.get_xattr (path, name, out error);
                check (error, "%s: %s".printf (path, name));
                value.names += name;
                value.values.add (new Bytes (data));
            }
            return value;
        }

        // The journal keeps it as JSON, in the same form as the first version of the mover, whose moves this resumes
        public string to_json () {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("mode").add_int_value (mode);
            builder.set_member_name ("uid").add_int_value (uid);
            builder.set_member_name ("gid").add_int_value (gid);
            builder.set_member_name ("times").begin_array ().add_int_value (atime_ns).add_int_value (mtime_ns).end_array ();
            builder.set_member_name ("attributes").begin_object ();
            for (int i = 0; i < names.length; i++) {
                var hex = new StringBuilder ();
                foreach (var b in values[i].get_data ())
                    hex.append_printf ("%02x", b);
                builder.set_member_name (names[i]).add_string_value (hex.str);
            }
            builder.end_object ();
            builder.set_member_name ("flags").add_int_value (flags);
            builder.set_member_name ("readonly").add_boolean_value (@readonly);
            builder.end_object ();
            var generator = new Json.Generator ();
            generator.root = builder.get_root ();
            return generator.to_data (null);
        }

        public static Metadata from_json (string text) throws MoveError {
            var value = new Metadata ();
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (text);
                var object = parser.get_root ().get_object ();
                value.mode = (uint) object.get_int_member ("mode");
                value.uid = (uint) object.get_int_member ("uid");
                value.gid = (uint) object.get_int_member ("gid");
                value.atime_ns = object.get_array_member ("times").get_int_element (0);
                value.mtime_ns = object.get_array_member ("times").get_int_element (1);
                value.flags = (uint) object.get_int_member ("flags");
                value.@readonly = object.has_member ("readonly") && object.get_boolean_member ("readonly");
                var attributes = object.get_object_member ("attributes");
                foreach (unowned string name in attributes.get_members ()) {
                    unowned string hex = attributes.get_string_member (name);
                    var data = new uint8[hex.length / 2];
                    for (int i = 0; i < data.length; i++)
                        data[i] = (uint8) ((hex[2 * i].xdigit_value () << 4) | hex[2 * i + 1].xdigit_value ());
                    value.names += name;
                    value.values.add (new Bytes (data));
                }
            } catch (Error e) {
                throw new MoveError.FAILED ("unreadable journal entry: " + e.message);
            }
            return value;
        }

        public void apply (string path, uint32 type) throws MoveError {
            if (Posix.lchown (path, (Posix.uid_t) uid, (Posix.gid_t) gid) != 0)
                check (errno, path);
            if (!Posix.S_ISLNK (type) && Posix.chmod (path, (Posix.mode_t) mode) != 0)
                check (errno, path);
            for (int i = 0; i < names.length; i++)
                check (Sys.set_xattr (path, names[i], values[i].get_data ()), "%s: %s".printf (path, names[i]));
            check (Sys.set_times (path, atime_ns, mtime_ns), path);
            if (flags != 0)
                check (Sys.set_flags (path, (int) flags), path);
        }
    }

    // A new, still empty file or directory gets the source's flags: nocow only takes effect then
    void prepare (string path, uint flags) throws MoveError {
        flags &= ~FLAGS_LAST;
        // Also when the source has none, if nocow came from the parent: such a file cannot take a compression property
        if (flags != 0 || (Sys.get_flags (path) & NOCOW) != 0)
            check (Sys.set_flags (path, (int) flags), path);
    }

    // Lifts immutable and append-only
    void unlock_path (string path) throws MoveError {
        var flags = (uint) Sys.get_flags (path);
        if ((flags & FLAGS_LAST) != 0)
            check (Sys.set_flags (path, (int) (flags & ~FLAGS_LAST)), path);
    }

    void remove_tree (string path) throws MoveError {
        Sys.Stat info;
        if (Sys.lstat (path, out info) != 0)
            return;
        if (Posix.S_ISDIR (info.mode)) {
            unlock_path (path);
            foreach (unowned string name in list (path))
                remove_tree (path + "/" + name);
            if (Posix.rmdir (path) != 0)
                check (errno, path);
        } else {
            if (!Posix.S_ISLNK (info.mode))
                unlock_path (path);
            if (Posix.unlink (path) != 0)
                check (errno, path);
        }
    }

    string[] list (string path) throws MoveError {
        string[] names = {};
        try {
            var dir = Dir.open (path);
            unowned string? name;
            while ((name = dir.read_name ()) != null)
                names += name;
        } catch (FileError e) {
            throw new MoveError.FAILED (e.message);
        }
        return names;
    }

    // One piece of a file: copied from the source, or cloned from a copy made earlier
    class Piece {
        public int64 offset;
        public int64 length;
        public string? other = null;  // relative path of the copy to clone from
        public int64 there;
    }

    class Job {
        public string path;  // relative
        public Sys.Stat info;
        public Metadata? meta = null;
        public Sys.Extent[] extents;
        public bool copied = false;
        public GenericArray<Piece> copies = new GenericArray<Piece> ();
        public GenericArray<Piece> clones = new GenericArray<Piece> ();
    }

    // A directory whose contents are all planned: it gets its metadata once they are written
    class Finish {
        public string path;
        public Metadata meta;
        public uint32 type;
    }

    class Removal {
        public string path;
        public bool directory;
        public bool subvolume;
    }

    public delegate void Progress (int64 done, int64 total);

    public class Mover {
        string source;
        string target;
        Sqlite.Database db;
        public int64 batch_max = BATCH_MAX;
        // How many copy at once: moved up and down after each batch, following the throughput
        public int threads = (int) uint.min (32, 2 * get_num_processors ());
        int threads_max = (int) uint.min (128, 8 * get_num_processors ());
        bool threads_fixed = false;
        int direction = 1;
        double last_rate = 0;
        int64 last_done = 0;
        int64 last_time = 0;
        // For tests: the process ends, as if interrupted, once this many batches have been recorded
        public int die_after = 0;
        unowned Progress? progress;
        // Top level names that are copied but also left in the source, which needs them until the very end
        string[] keep;

        int64 done = 0;
        int64 total = 0;
        int64 shown = 0;
        int64 pending_bytes = 0;
        int64 untrimmed = 0;
        int64 room = BATCH_MIN;
        int flushes = 0;
        Stats stats = new Stats ();
        GenericArray<Job> jobs = new GenericArray<Job> ();  // small files waiting to be copied
        GenericArray<Job> links = new GenericArray<Job> ();  // further names of hard linked files
        GenericArray<string> link_targets = new GenericArray<string> ();
        GenericArray<Finish> finishes = new GenericArray<Finish> ();  // directories, innermost first
        GenericArray<Removal> pending = new GenericArray<Removal> ();  // sources to delete after the next flush, in order

        public Mover (string source, string target, string journal, string[] keep) throws MoveError {
            this.source = source;
            this.target = target;
            this.keep = keep;
            arm ();
            var wanted = int.parse (Environment.get_variable ("OCULUS_MOVE_THREADS") ?? "0");
            if (wanted > 0) {
                threads = wanted;
                threads_fixed = true;
            }
            if (Sqlite.Database.open (journal, out db) != Sqlite.OK)
                throw new MoveError.FAILED ("cannot open the journal: " + db.errmsg ());
            sql ("""
                PRAGMA synchronous=FULL;
                CREATE TABLE IF NOT EXISTS extent (address INTEGER, inner INTEGER, length INTEGER, path BLOB, offset INTEGER);
                CREATE INDEX IF NOT EXISTS extent_address ON extent (address, inner);
                CREATE TABLE IF NOT EXISTS link (volume INTEGER, inode INTEGER, path BLOB, PRIMARY KEY (volume, inode));
                CREATE TABLE IF NOT EXISTS meta (path BLOB PRIMARY KEY, value TEXT);
                CREATE TABLE IF NOT EXISTS copied (path BLOB PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS partial (path BLOB PRIMARY KEY, offset INTEGER);
                CREATE TABLE IF NOT EXISTS total (name TEXT PRIMARY KEY, bytes INTEGER);
                BEGIN;
            """);
        }

        string at (string root, string relative) {
            return relative == "" ? root : root + "/" + relative;
        }

        // -- journal -------------------------------------------------------------------------------------------------

        void sql (string text) throws MoveError {
            string error;
            if (db.exec (text, null, out error) != Sqlite.OK)
                throw new MoveError.FAILED ("journal: " + error);
        }

        Sqlite.Statement statement (string text) throws MoveError {
            Sqlite.Statement result;
            if (db.prepare_v2 (text, -1, out result) != Sqlite.OK)
                throw new MoveError.FAILED ("journal: " + db.errmsg ());
            return result;
        }

        // Paths are stored as blobs: they need not be UTF-8
        void bind_path (Sqlite.Statement s, int index, string path) {
            s.bind_blob (index, path, path.length);
        }

        string column_path (Sqlite.Statement s, int index) {
            unowned uint8[] data = (uint8[]) s.column_blob (index);
            var length = s.column_bytes (index);
            var copy = new uint8[length + 1];
            if (length > 0)
                Memory.copy (copy, data, length);
            return ((string) copy).dup ();
        }

        void write (Sqlite.Statement s) throws MoveError {
            if (s.step () != Sqlite.DONE)
                throw new MoveError.FAILED ("journal: " + db.errmsg ());
        }

        bool exists (string table, string path) throws MoveError {
            var s = statement ("SELECT 1 FROM " + table + " WHERE path=?");
            bind_path (s, 1, path);
            return s.step () == Sqlite.ROW;
        }

        Metadata? recorded (string path) throws MoveError {
            var s = statement ("SELECT value FROM meta WHERE path=?");
            bind_path (s, 1, path);
            return s.step () == Sqlite.ROW ? Metadata.from_json (s.column_text (0)) : null;
        }

        void record (string path, Metadata value) throws MoveError {
            var s = statement ("INSERT OR REPLACE INTO meta VALUES (?, ?)");
            bind_path (s, 1, path);
            s.bind_text (2, value.to_json ());
            write (s);
        }

        int64 get_total (string name, int64 otherwise) throws MoveError {
            var s = statement ("SELECT bytes FROM total WHERE name=?");
            s.bind_text (1, name);
            return s.step () == Sqlite.ROW ? s.column_int64 (0) : otherwise;
        }

        void set_total (string name, int64 value) throws MoveError {
            var s = statement ("INSERT OR REPLACE INTO total VALUES (?, ?)");
            s.bind_text (1, name);
            s.bind_int64 (2, value);
            write (s);
        }

        // -- batches -------------------------------------------------------------------------------------------------

        // Progress is the space the source has given back since the move began. The total is what it took up on disk then,
        // compressed and with shared data counted once, so the bytes read from files (`done`) cannot be held against it
        void report () throws MoveError {
            if (progress == null)
                return;
            int64 available, used;
            // What was just deleted counts as free only once it is committed
            check (Sys.sync_fs (source), source);
            check (Sys.free_space (source, out available, out used), source);
            shown = int64.max (shown, (total - used).clamp (0, total));
            progress (shown, total);
        }

        void measure () throws MoveError {
            int64 available, used;
            check (Sys.free_space (target, out available, out used), target);
            if (available < FREE_MIN)
                throw new MoveError.NO_SPACE ("%s MiB free".printf ((available / MIB).to_string ()));
            room = int64.max (BATCH_MIN, int64.min (batch_max, available / 4));
        }

        // Copies everything planned: data first, then what is cloned from it, then the files' metadata, then links
        void copy () throws MoveError {
            var batch = jobs;
            stats.note ("plan");
            parallel (batch.length, threads, (i) => { copy_data (batch[i]); });
            point ("data");
            stats.note ("copy");
            parallel (batch.length, threads, (i) => { clone_data (batch[i]); });
            point ("cloned");
            parallel (batch.length, threads, (i) => {
                batch[i].meta.apply (at (target, batch[i].path), batch[i].info.mode);
                point ("applied");
            });
            stats.note ("metadata");
            for (int i = 0; i < links.length; i++) {
                var path = at (target, links[i].path);
                var first = at (target, link_targets[i]);
                var recorded_first = recorded (link_targets[i]);
                var flags = recorded_first != null ? recorded_first.flags : (uint) Sys.get_flags (first);
                remove_tree (path);
                unlock_path (first);
                point ("unlocked");
                if (Posix.link (first, path) != 0)
                    check (errno, path);
                point ("linked");
                if ((flags & FLAGS_LAST) != 0)
                    check (Sys.set_flags (first, (int) flags), first);
            }
            // Writing into a directory changes its times, and a read only or immutable one takes nothing more
            for (int i = 0; i < finishes.length; i++) {
                var path = at (target, finishes[i].path);
                finishes[i].meta.apply (path, finishes[i].type);
                if (finishes[i].meta.@readonly)
                    command ({ "btrfs", "property", "set", "-ts", path, "ro", "true" });
                point ("finished");
            }
            finishes = new GenericArray<Finish> ();
            stats.note ("folders");
            jobs = new GenericArray<Job> ();
            links = new GenericArray<Job> ();
            link_targets = new GenericArray<string> ();
        }

        void copy_data (Job job) throws MoveError {
            var path = at (target, job.path);
            remove_tree (path);
            if (!Posix.S_ISREG (job.info.mode)) {
                if (Posix.S_ISLNK (job.info.mode)) {
                    try {
                        if (Posix.symlink (FileUtils.read_link (at (source, job.path)), path) != 0)
                            check (errno, path);
                    } catch (FileError e) {
                        throw new MoveError.FAILED (e.message);
                    }
                } else if (Posix.mknod (path, (Posix.mode_t) job.info.mode, (Posix.dev_t) job.info.rdev) != 0) {
                    check (errno, path);
                }
                return;
            }
            var made = Posix.open (path, Posix.O_WRONLY | Posix.O_CREAT | Posix.O_EXCL, 0600);
            if (made < 0)
                check (errno, path);
            Posix.close (made);
            point ("created");
            prepare (path, job.meta.flags);
            transfer (at (source, job.path), path, job.info.size, job.copies);
        }

        void transfer (string from, string to, int64 size, GenericArray<Piece> pieces) throws MoveError {
            var output = Posix.open (to, Posix.O_RDWR | Posix.O_NOFOLLOW);
            if (output < 0)
                check (errno, to);
            var input = -1;
            try {
                if (Posix.ftruncate (output, (Posix.off_t) size) != 0)
                    check (errno, to);
                if (pieces.length > 0) {
                    input = Posix.open (from, Posix.O_RDONLY | Posix.O_NOFOLLOW);
                    if (input < 0)
                        check (errno, from);
                    for (int i = 0; i < pieces.length; i++)
                        check (Sys.copy (input, output, pieces[i].offset, pieces[i].length), from);
                }
            } finally {
                if (input >= 0)
                    Posix.close (input);
                Posix.close (output);
            }
        }

        void clone_data (Job job) throws MoveError {
            if (job.clones.length == 0)
                return;
            var path = at (target, job.path);
            var output = Posix.open (path, Posix.O_RDWR | Posix.O_NOFOLLOW);
            if (output < 0)
                check (errno, path);
            var rest = new GenericArray<Piece> ();
            try {
                for (int i = 0; i < job.clones.length; i++) {
                    var piece = job.clones[i];
                    var other = Posix.open (at (target, piece.other), Posix.O_RDONLY | Posix.O_NOFOLLOW);
                    var error = other < 0 ? errno : Sys.clone (output, other, piece.there, piece.length, piece.offset);
                    if (other >= 0)
                        Posix.close (other);
                    // An unaligned tail, a nocow mismatch, or the other copy since removed: write the data instead
                    if (error == Posix.EINVAL || error == Posix.ENOENT || error == Posix.EOPNOTSUPP || error == Posix.EXDEV)
                        rest.add (piece);
                    else
                        check (error, path);
                }
            } finally {
                Posix.close (output);
            }
            if (rest.length > 0)
                transfer (at (source, job.path), path, job.info.size, rest);
        }

        // Makes the copy durable, records it, then gives the source's space back
        void flush () throws MoveError {
            copy ();
            check (Sys.sync_fs (target), target);
            for (int i = 0; i < pending.length; i++) {
                var s = statement ("INSERT OR IGNORE INTO copied VALUES (?)");
                bind_path (s, 1, pending[i].path);
                write (s);
            }
            set_total ("done", done);
            stats.note ("sync");
            point ("synced");
            sql ("COMMIT; BEGIN;");
            point ("committed");
            if (die_after > 0 && ++flushes == die_after)
                Process.exit (9);
            stats.note ("record");
            var files = pending.length;
            release ();
            stats.note ("delete");
            report ();
            measure ();
            adapt (files);
        }

        // Climbs towards the thread count the processors and disk do most with: carry on while the rate holds or rises,
        // turn back when it falls
        void adapt (int files) {
            var now = get_monotonic_time ();
            // A file costs something to move whatever its size
            int64 work = done - last_done + files * (int64) 16384;
            if (threads_fixed || work < 8 * 1024 * 1024 || now <= last_time)
                return;
            double rate = (double) work / (now - last_time);
            if (rate < last_rate * 0.95)
                direction = -direction;
            threads = (direction > 0 ? threads + threads / 3 + 1 : threads - threads / 4 - 1).clamp (4, int.max (4, threads_max));
            last_rate = rate;
            last_done = done;
            last_time = now;
            if (Environment.get_variable ("OCULUS_MOVE_STATS") != null)
                printerr ("  rate %.0f MB/s, next %d threads\n", rate, threads);
        }

        void release () throws MoveError {
            var batch = pending;
            parallel (batch.length, threads, (i) => {
                if (batch[i].directory || batch[i].subvolume)
                    return;
                var path = at (source, batch[i].path);
                Sys.Stat info;
                if (Sys.lstat (path, out info) != 0)
                    return;
                if (!Posix.S_ISLNK (info.mode))
                    unlock_path (path);
                if (Posix.unlink (path) != 0)
                    check (errno, path);
                point ("releasing");
            });
            // Directories after their contents, in the order they were finished
            for (int i = 0; i < batch.length; i++) {
                var path = at (source, batch[i].path);
                Sys.Stat info;
                if (!(batch[i].directory || batch[i].subvolume) || Sys.lstat (path, out info) != 0)
                    continue;
                if (batch[i].subvolume)
                    command ({ "btrfs", "subvolume", "delete", path });
                else if (Posix.rmdir (path) != 0)
                    check (errno, path);
            }
            pending = new GenericArray<Removal> ();
            untrimmed += pending_bytes;
            pending_bytes = 0;
            // Trimming is slow, and only needed to get the space back on the disk: wait until it is wanted
            int64 available, used;
            check (Sys.free_space (target, out available, out used), target);
            if (untrimmed >= int64.min (TRIM_MAX, available / 4))
                trim ();
        }

        void trim () throws MoveError {
            stats.note ("delete");
            check (Sys.sync_fs (source), source);
            check (Sys.trim (source), source);
            untrimmed = 0;
            stats.note ("trim");
        }

        void queue (string path, bool directory = false, bool subvolume = false) {
            var removal = new Removal ();
            removal.path = path;
            removal.directory = directory;
            removal.subvolume = subvolume;
            pending.add (removal);
        }

        // -- files ---------------------------------------------------------------------------------------------------

        // Splits [start, size) of a file into what is copied and what is cloned from data already (or about to be)
        // copied. Gives up to `limit` bytes and returns the offset it got to.
        int64 plan (Job job, int64 start, int64 limit) throws MoveError {
            int64 reached = start;
            int64 taken = 0;
            var find = statement ("SELECT inner, length, path, offset FROM extent WHERE address=? AND inner<=? AND inner+length>? ORDER BY inner DESC LIMIT 1");
            var remember = statement ("INSERT INTO extent VALUES (?, ?, ?, ?, ?)");
            foreach (var extent in job.extents) {
                int64 offset = (int64) extent.offset;
                int64 end = int64.min (offset + (int64) extent.length, job.info.size);
                if (end <= reached)
                    continue;
                int64 inner = (int64) extent.inner;
                if (offset < reached) {
                    inner += reached - offset;
                    offset = reached;
                }
                while (offset < end) {
                    if (taken >= limit)
                        return offset;
                    var piece = new Piece ();
                    piece.offset = offset;
                    piece.length = int64.min (end - offset, limit - taken);
                    if (piece.length < end - offset)
                        piece.length = int64.max (4096, piece.length / 4096 * 4096);
                    piece.length = int64.min (piece.length, CHUNK);
                    if (extent.address != 0) {
                        find.reset ();
                        find.bind_int64 (1, (int64) extent.address);
                        find.bind_int64 (2, inner);
                        find.bind_int64 (3, inner);
                        if (find.step () == Sqlite.ROW) {
                            var skip = inner - find.column_int64 (0);
                            piece.length = int64.min (piece.length, find.column_int64 (1) - skip);
                            piece.other = column_path (find, 2);
                            piece.there = find.column_int64 (3) + skip;
                        }
                        find.reset ();
                        if (piece.other == null) {
                            remember.reset ();
                            remember.bind_int64 (1, (int64) extent.address);
                            remember.bind_int64 (2, inner);
                            remember.bind_int64 (3, piece.length);
                            bind_path (remember, 4, job.path);
                            remember.bind_int64 (5, offset);
                            write (remember);
                        }
                    }
                    if (piece.other == null)
                        job.copies.add (piece);
                    else
                        job.clones.add (piece);
                    offset += piece.length;
                    inner += piece.length;
                    taken += piece.length;
                    reached = offset;
                }
            }
            return job.info.size;
        }

        void count (GenericArray<Piece> pieces) {
            for (int i = 0; i < pieces.length; i++) {
                pending_bytes += pieces[i].length;
                done += pieces[i].length;
            }
        }

        // A file too big for one batch: copied in segments, each recorded and then punched out of the source
        void move_large (Job job) throws MoveError {
            flush ();
            var from = at (source, job.path);
            var to = at (target, job.path);
            var s = statement ("SELECT offset FROM partial WHERE path=?");
            bind_path (s, 1, job.path);
            int64 start = 0;
            if (s.step () == Sqlite.ROW)
                start = s.column_int64 (0);
            s = null;
            record (job.path, job.meta);
            // Nothing else is planned here, so this records only what the source looked like, before it is touched
            sql ("COMMIT; BEGIN;");
            point ("large-recorded");
            if (start == 0) {
                remove_tree (to);
                var made = Posix.open (to, Posix.O_WRONLY | Posix.O_CREAT | Posix.O_EXCL, 0600);
                if (made < 0)
                    check (errno, to);
                Posix.close (made);
                prepare (to, job.meta.flags);
            } else {
                unlock_path (to);
            }
            // Its flags are remembered; lifted here so that it can be punched and deleted
            unlock_path (from);
            point ("large-lifted");
            while (true) {
                job.copies = new GenericArray<Piece> ();
                job.clones = new GenericArray<Piece> ();
                var reached = plan (job, start, room);
                var part = job;
                // A fragmented file has thousands of small pieces: one thread takes a run of them with the files open once
                var runs = new GenericArray<GenericArray<Piece>> ();
                int64 gathered = CHUNK;
                for (int i = 0; i < job.copies.length; i++) {
                    if (gathered >= CHUNK || runs[runs.length - 1].length >= 512) {
                        runs.add (new GenericArray<Piece> ());
                        gathered = 0;
                    }
                    runs[runs.length - 1].add (job.copies[i]);
                    gathered += job.copies[i].length;
                }
                stats.note ("plan");
                transfer (from, to, job.info.size, new GenericArray<Piece> ());
                parallel (runs.length, threads, (i) => { transfer (from, to, part.info.size, runs[i]); });
                clone_data (job);
                stats.note ("copy-large");
                count (job.copies);
                count (job.clones);
                point ("large-copied");
                if (reached >= job.info.size)
                    break;
                var p = statement ("INSERT OR REPLACE INTO partial VALUES (?, ?)");
                bind_path (p, 1, job.path);
                p.bind_int64 (2, reached);
                write (p);
                flush ();
                point ("large-partial");
                var input = Posix.open (from, Posix.O_RDWR | Posix.O_NOFOLLOW);
                if (input < 0)
                    check (errno, from);
                var error = Sys.punch (input, reached);
                Posix.close (input);
                check (error, from);
                stats.note ("punch");
                point ("large-punched");
                start = reached;
            }
            job.meta.apply (to, job.info.mode);
            point ("large-applied");
            queue (job.path);
        }

        // -- the tree ------------------------------------------------------------------------------------------------

        // Reads what is needed of one entry; runs on many threads, so it looks and does not touch
        Job scan (string relative) throws MoveError {
            var path = at (source, relative);
            var job = new Job ();
            job.path = relative;
            check (Sys.lstat (path, out job.info), path);
            if (Posix.S_ISDIR (job.info.mode))
                return job;
            job.meta = Metadata.read (path, job.info);
            if (Posix.S_ISREG (job.info.mode)) {
                var input = Posix.open (path, Posix.O_RDONLY | Posix.O_NOFOLLOW);
                if (input < 0)
                    check (errno, path);
                int error;
                job.extents = Sys.extents (input, job.info.ino, out error);
                Posix.close (input);
                check (error, path);
            }
            return job;
        }

        void add (Job job) throws MoveError {
            if (job.copied) {
                queue (job.path);
                return;
            }
            // Looked up whatever the link count says now: the last name left of a hard linked file has a count of one
            var s = statement ("SELECT path FROM link WHERE volume=? AND inode=?");
            s.bind_int64 (1, (int64) job.info.dev);
            s.bind_int64 (2, (int64) job.info.ino);
            if (s.step () == Sqlite.ROW) {
                var first = column_path (s, 0);
                if (first != job.path) {
                    links.add (job);
                    link_targets.add (first);
                    queue (job.path);
                    return;
                }
            }
            s = null;
            // An interrupted run may have left it lifted or punched: what was recorded then is what it was
            job.meta = recorded (job.path) ?? job.meta;
            var large = Posix.S_ISREG (job.info.mode) && (job.info.size > LARGE || exists ("partial", job.path));
            // A large file is recorded in pieces: its other names may only be linked to it once all of it is there
            if (large)
                move_large (job);
            if (job.info.nlink > 1) {
                // Its other names are linked later, possibly after its lock was lifted to delete this one
                record (job.path, job.meta);
                var l = statement ("INSERT OR REPLACE INTO link VALUES (?, ?, ?)");
                l.bind_int64 (1, (int64) job.info.dev);
                l.bind_int64 (2, (int64) job.info.ino);
                bind_path (l, 3, job.path);
                write (l);
            }
            if (large)
                return;
            if (Posix.S_ISREG (job.info.mode)) {
                plan (job, 0, int64.MAX);
                count (job.copies);
                count (job.clones);
            }
            jobs.add (job);
            queue (job.path);
            if (pending_bytes >= room || pending.length >= BATCH_ENTRIES)
                flush ();
        }

        void move_directory (string relative, Sys.Stat info, Sys.Stat? parent) throws MoveError {
            var from = at (source, relative);
            var to = at (target, relative);
            var subvolume = parent != null && info.ino == 256 && info.dev != parent.dev;
            var names = list (from);
            if (names.length == 0 && exists ("copied", relative)) {
                // Everything in it was copied before it was marked: only the source is left to remove
                queue (relative, !subvolume, subvolume);
                return;
            }
            var value = recorded (relative);
            if (value == null) {
                // Remembered, because emptying a directory changes its times and an interrupted run comes back to it
                value = Metadata.read (from, info);
                if (info.ino == 256) {
                    try {
                        string output;
                        Process.spawn_sync (null, { "btrfs", "property", "get", "-ts", from, "ro" }, null,
                                            SpawnFlags.SEARCH_PATH, null, out output, null, null);
                        value.@readonly = "ro=true" in output;
                    } catch (SpawnError e) {
                        throw new MoveError.FAILED (e.message);
                    }
                }
                // Kept before the source is unlocked. Recording must not take planned, uncopied files with it
                if (value.@readonly || (value.flags & FLAGS_LAST) != 0) {
                    flush ();
                    record (relative, value);
                    sql ("COMMIT; BEGIN;");
                } else {
                    record (relative, value);
                }
            }
            if (parent != null) {
                if (FileUtils.test (to, FileTest.IS_DIR)) {
                    // Finished, then interrupted before that was recorded: it is to be filled again
                    if (value.@readonly)
                        command ({ "btrfs", "property", "set", "-f", "-ts", to, "ro", "false" });
                    unlock_path (to);
                } else {
                    if (subvolume)
                        command ({ "btrfs", "subvolume", "create", to });
                    else if (Posix.mkdir (to, 0700) != 0)
                        check (errno, to);
                    point ("directory-made");
                    prepare (to, value.flags);
                }
            }
            if (value.@readonly)
                command ({ "btrfs", "property", "set", "-f", "-ts", from, "ro", "false" });
            if ((value.flags & FLAGS_LAST) != 0)
                check (Sys.set_flags (from, (int) (value.flags & ~FLAGS_LAST)), from);
            point ("source-lifted");

            string[] wanted = {};
            foreach (unowned string name in names) {
                if (!(parent == null && name in keep))
                    wanted += relative == "" ? name : relative + "/" + name;
            }
            var found = new Job[wanted.length];
            stats.note ("plan");
            parallel (wanted.length, threads, (i) => { found[i] = scan (wanted[i]); });
            stats.note ("scan");
            foreach (var job in found) {
                if (Posix.S_ISDIR (job.info.mode)) {
                    move_directory (job.path, job.info, info);
                    continue;
                }
                job.copied = exists ("copied", job.path);
                try {
                    add (job);
                } catch (MoveError e) {
                    e.message = "%s: %s".printf (job.path, e.message);
                    throw e;
                }
            }

            if (parent == null)
                return;
            var finish = new Finish ();
            finish.path = relative;
            finish.meta = value;
            finish.type = info.mode;
            finishes.add (finish);
            queue (relative, !subvolume, subvolume);
        }

        // Empties the source into the target, which must exist. The two top directories are left in place, the target
        // with the source's owner, mode, attributes and times.
        public void run (Progress? progress = null) throws MoveError {
            this.progress = progress;
            check (Sys.sync_fs (source), source);
            total = get_total ("total", -1);
            if (total < 0) {
                int64 available;
                check (Sys.free_space (source, out available, out total), source);
                set_total ("total", total);
            }
            done = get_total ("done", 0);
            Sys.Stat info;
            check (Sys.lstat (source, out info), source);
            var value = recorded ("");
            if (value == null) {
                value = Metadata.read (source, info);
                record ("", value);
            }
            sql ("COMMIT; BEGIN;");
            report ();
            measure ();
            last_done = done;
            last_time = get_monotonic_time ();
            // A run interrupted at the very end has already given the target the source's flags
            unlock_path (target);
            move_directory ("", info, null);
            flush ();
            trim ();
            foreach (unowned string name in keep) {
                var kept = at (source, name);
                if (FileUtils.test (kept, FileTest.EXISTS)) {
                    var copy = at (target, name);
                    remove_tree (copy);
                    command ({ "cp", "-a", "--reflink=never", kept, copy });
                }
            }
            value.apply (target, info.mode);
            point ("root");
            check (Sys.sync_fs (target), target);
            stats.note ("finish");
            if (Environment.get_variable ("OCULUS_MOVE_STATS") != null)
                stats.print ();
        }
    }
}
