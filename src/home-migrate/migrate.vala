// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Oculus Desktop Project
//
// Move a systemd-homed LUKS home into a btrfs subvolume home, in place (ADR 0028).
//
// The login hook (pam_oculus_home_migrate) sends the user name and password on one line each. Replies are lines:
// "progress DONE TOTAL", "state NAME", "ask WHAT", and last "ok", "skip" (sign in as before), "fail REASON" or
// "stopped REASON". The work goes on if the other end disappears.
//
// Phases, recorded in STATE/USER.json: "moving" (files are split between the image and the new subvolume; needs the
// password to go on), "switch" (all files moved; the account is being pointed at them), "verify" (switched; the empty
// image is deleted after the first successful activation). A home in "moving" or "switch" must not be signed into.

public errordomain MigrateError {
    // Not to be migrated now; sign in as before
    SKIP,
    // Could be once something the person can do something about has changed: "battery" or "space BYTES"
    BLOCKED,
    FAILED
}

namespace Migrate {
    const int64 FREE_TO_START = 2 * (int64) 1024 * 1024 * 1024;
    const string ENCRYPT_PENDING = "/var/lib/oculus-disks/encrypting";

    public class Result {
        public int status;
        public string output = "";
        public string errors = "";
    }

    public delegate void Say (string line);
    public delegate string Ask ();

    public class Paths {
        public string user;
        public string state;
        public string journal;
        public string image;
        public string old_image;
        public string staging;
        public string home;
        public string record;
        public string raw;

        public Paths (string user, string state_dir, string run_dir) {
            this.user = user;
            state = state_dir + "/" + user + ".json";
            journal = state_dir + "/" + user + ".db";
            image = "/var/home/" + user + ".home";
            old_image = "/var/home/." + user + ".home.migrated";
            staging = "/var/home/." + user + ".migrating";
            home = "/var/home/" + user + ".homedir";
            record = "/var/lib/systemd/home/" + user + ".identity";
            raw = run_dir + "/" + user;
        }
    }

    // What the migration asks of the computer; the tests stand in for it
    public class Host {
        public virtual Result run (string[] argv, string? password = null) throws MigrateError {
            var full = argv;
            if (argv[0] == "homectl") {
                // Never fall back to asking someone else for a password: that would hang here unseen
                full = { "homectl", "--no-ask-password" };
                foreach (unowned string word in argv[1:argv.length])
                    full += word;
            }
            var environment = Environ.get ();
            if (password != null)
                environment = Environ.set_variable ((owned) environment, "PASSWORD", password, true);
            var result = new Result ();
            try {
                // Standard input is /dev/null: the socket the service was given must not be read by anyone else
                int status;
                Process.spawn_sync (null, full, environment, SpawnFlags.SEARCH_PATH, null,
                                    out result.output, out result.errors, out status);
                result.status = status == 0 ? 0 : 1;
            } catch (SpawnError e) {
                throw new MigrateError.FAILED (e.message);
            }
            return result;
        }

        public void must (string[] argv, string? password = null) throws MigrateError {
            var result = run (argv, password);
            if (result.status != 0) {
                var words = argv[0:int.min (3, argv.length)];
                throw new MigrateError.FAILED ("%s: %s".printf (string.joinv (" ", words), result.errors.strip ()));
            }
        }

        // Asks homed over D-Bus, which answers yes or no. homectl asks for another password instead, and waits
        public virtual bool password_opens (string user, string password) {
            var secret = new Json.Builder ();
            secret.begin_object ().set_member_name ("password").begin_array ().add_string_value (password)
                .end_array ().end_object ();
            var generator = new Json.Generator ();
            generator.root = secret.get_root ();
            try {
                Bus.get_sync (BusType.SYSTEM).call_sync (
                    "org.freedesktop.home1", "/org/freedesktop/home1", "org.freedesktop.home1.Manager",
                    "AuthenticateHome", new Variant ("(ss)", user, generator.to_data (null)), null,
                    DBusCallFlags.NONE, 300000);
            } catch (Error e) {
                printerr ("%s: not authenticated: %s\n", user, e.message);
                return false;
            }
            return true;
        }

        // Storage and file system type, from the account's record; nulls if there is none
        public virtual void record_storage (Paths paths, out string? storage, out string? fstype) throws MigrateError {
            storage = null;
            fstype = null;
            var result = run ({ "homectl", "inspect", paths.user, "--json=short" });
            if (result.status != 0)
                return;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (result.output);
                var record = parser.get_root ().get_object ();
                // What homed goes by here comes first: an adopted account keeps the old value elsewhere for a while
                var bound = first (record, "binding");
                var status = first (record, "status");
                Json.Object? machine = null;
                if (record.has_member ("perMachine") && record.get_array_member ("perMachine").get_length () > 0)
                    machine = record.get_array_member ("perMachine").get_object_element (0);
                storage = text (bound, "storage") ?? text (machine, "storage") ?? text (record, "storage");
                fstype = text (status, "fileSystemType") ?? text (machine, "fileSystemType")
                    ?? text (record, "fileSystemType");
            } catch (Error e) {
                throw new MigrateError.FAILED ("unreadable account record: " + e.message);
            }
        }

        static Json.Object? first (Json.Object record, string name) {
            if (!record.has_member (name))
                return null;
            var members = record.get_object_member (name);
            foreach (unowned string key in members.get_members ())
                return members.get_object_member (key);
            return null;
        }

        static string? text (Json.Object? object, string name) {
            return object != null && object.has_member (name) ? object.get_string_member (name) : null;
        }

        public virtual bool has_record (Paths paths) {
            return FileUtils.test (paths.record, FileTest.EXISTS);
        }

        public virtual bool on_mains_power () {
            var supplies = "/sys/class/power_supply";
            var found = false;
            try {
                var dir = Dir.open (supplies);
                unowned string? name;
                while ((name = dir.read_name ()) != null) {
                    string kind, online;
                    try {
                        FileUtils.get_contents (supplies + "/" + name + "/type", out kind);
                        if (kind.strip () != "Mains")
                            continue;
                        FileUtils.get_contents (supplies + "/" + name + "/online", out online);
                    } catch (FileError e) {
                        continue;
                    }
                    found = true;
                    if (online.strip () == "1")
                        return true;
                }
            } catch (FileError e) {
                return true;
            }
            return !found;
        }

        public virtual string home_filesystem () throws MigrateError {
            return run ({ "findmnt", "-no", "FSTYPE", "--target", "/var/home" }).output.strip ();
        }

        public virtual bool system_disk_encrypted () throws MigrateError {
            var source = run ({ "findmnt", "--noheadings", "--nofsroot", "--output", "SOURCE", "--target", "/var/home" })
                .output.strip ();
            var kinds = run ({ "lsblk", "--inverse", "--noheadings", "--raw", "--output", "TYPE", source })
                .output.split_set (" \n");
            try {
                if (Dir.open (ENCRYPT_PENDING).read_name () != null)
                    return false;
            } catch (FileError e) {
                // No directory: nothing is pending
            }
            return "crypt" in kinds;
        }

        // Opens the volume a second time and moves the files out of it
        public virtual void move_files (Paths paths, bool started, Say say) throws MigrateError, MoveError {
            if (DirUtils.create_with_parents (paths.raw, 0700) != 0)
                throw new MigrateError.FAILED ("cannot create " + paths.raw);
            if (!is_mounted (paths.raw)) {
                // Without homed's ID mapping: owners are copied as they are on disk
                must ({ "mount", "-o", "compress=zstd:1", "/dev/mapper/home-" + paths.user, paths.raw });
            }
            Move.check (Sys.trim (paths.raw), paths.raw);
            int64 available, used;
            Move.check (Sys.free_space ("/var/home", out available, out used), "/var/home");
            if (!started && available < FREE_TO_START)
                throw new MigrateError.BLOCKED ("space %s".printf ((FREE_TO_START - available).to_string ()));
            if (!FileUtils.test (paths.staging, FileTest.EXISTS)) {
                must ({ "btrfs", "subvolume", "create", paths.staging });
                FileUtils.chmod (paths.staging, 0700);
                must ({ "btrfs", "property", "set", paths.staging, "compression", "zstd" });
            }
        }

        public bool is_mounted (string path) throws MigrateError {
            return run ({ "mountpoint", "-q", path }).status == 0;
        }
    }

    public class Migration {
        Host host;
        public Paths paths;
        unowned Say say;

        public Migration (Host host, Paths paths, Say say) {
            this.host = host;
            this.paths = paths;
            this.say = say;
        }

        public string? phase () throws MigrateError {
            if (!FileUtils.test (paths.state, FileTest.EXISTS))
                return null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_file (paths.state);
                return parser.get_root ().get_object ().get_string_member ("phase");
            } catch (Error e) {
                throw new MigrateError.FAILED ("unreadable state: " + e.message);
            }
        }

        bool started () throws MigrateError {
            var now = phase ();
            return now == "moving" || now == "switch";
        }

        void set_phase (string? value) throws MigrateError {
            if (value == null) {
                FileUtils.unlink (paths.state);
                FileUtils.unlink (paths.journal);
            } else {
                var temporary = paths.state + ".new";
                var text = "{\"phase\": \"%s\"}".printf (value);
                var file = Posix.open (temporary, Posix.O_WRONLY | Posix.O_CREAT | Posix.O_TRUNC, 0644);
                if (file < 0 || Posix.write (file, text, text.length) != text.length || Posix.fchmod (file, 0644) != 0
                    || Posix.fsync (file) != 0 || FileUtils.rename (temporary, paths.state) != 0)
                    throw new MigrateError.FAILED ("cannot record the state: " + Posix.strerror (errno));
                Posix.close (file);
            }
            var directory = Posix.open (Path.get_dirname (paths.state), Posix.O_RDONLY);
            if (directory >= 0) {
                Posix.fsync (directory);
                Posix.close (directory);
            }
        }

        // Throws SKIP or BLOCKED unless a migration should start. A started one is always continued
        public void gate () throws MigrateError {
            if (!host.has_record (paths))
                throw new MigrateError.SKIP ("not a homed account");
            string? storage, fstype;
            host.record_storage (paths, out storage, out fstype);
            if (storage != "luks" || (fstype != null && fstype != "btrfs"))
                throw new MigrateError.SKIP ("not a LUKS btrfs home");
            if (host.home_filesystem () != "btrfs")
                throw new MigrateError.SKIP ("/var/home is not btrfs");
            if (!host.system_disk_encrypted ())
                throw new MigrateError.SKIP ("the system disk is not encrypted");
            if (!host.on_mains_power ())
                throw new MigrateError.BLOCKED ("battery");
        }

        bool mapped () {
            return FileUtils.test ("/dev/mapper/home-" + paths.user, FileTest.EXISTS);
        }

        void unmount_raw () throws MigrateError {
            if (host.is_mounted (paths.raw))
                host.must ({ "umount", paths.raw });
        }

        void deactivate () throws MigrateError {
            for (int i = 0; i < 30; i++) {
                if (host.run ({ "homectl", "deactivate", paths.user }).status == 0 || !mapped ())
                    return;
                Thread.usleep (1000000);
            }
            throw new MigrateError.FAILED ("the home is still in use");
        }

        public void move (string password) throws MigrateError, MoveError {
            var resuming = phase () == "moving";
            if (!resuming)
                gate ();
            // A run that died left the home open, and homed then calls it busy rather than check a password. Nobody can
            // be signed into a half moved home, so closing it first takes nothing from anyone
            if (resuming && mapped ()) {
                unmount_raw ();
                deactivate ();
            }
            // Before any homectl call: given a wrong password, homectl waits for another one
            if (!host.password_opens (paths.user, password))
                throw new MigrateError.SKIP ("wrong password");  // The login says so
            // Without discard, what is deleted inside the image is never returned to the disk, and on a nearly full
            // disk homed refuses to open the home at all
            host.run ({ "homectl", "update", paths.user, "--auto-resize-mode=off", "--luks-discard=true" }, password);
            // The password is checked by opening the home with it. One left open (an interrupted run, or a session)
            // would take any password, so close it first; a home that is in use cannot be closed, and is not touched
            if (mapped ()) {
                unmount_raw ();
                try {
                    deactivate ();
                } catch (MigrateError e) {
                    throw new MigrateError.SKIP (e.message);
                }
            }
            if (host.run ({ "homectl", "activate", paths.user }, password).status != 0)
                throw new MigrateError.SKIP ("the home did not open");  // A wrong password: let the login say so
            try {
                host.move_files (paths, resuming, say);
                set_phase ("moving");
                // homed cannot open a home without its identity, and an interrupted run has to open this one again
                var mover = new Move.Mover (paths.raw + "/" + paths.user, paths.staging, paths.journal,
                                            { ".identity", ".identity-blob" });
                int64 last = 0;
                mover.run ((done, total) => {
                    if (get_monotonic_time () - last >= 1000000) {
                        last = get_monotonic_time ();
                        say ("progress %s %s".printf (int64.min (done, total).to_string (), total.to_string ()));
                    }
                });
                set_phase ("switch");
            } finally {
                // Also after a failure: nothing may be left open for another login to walk into
                try {
                    unmount_raw ();
                    deactivate ();
                } catch (MigrateError e) {
                    printerr ("%s: %s\n", paths.user, e.message);
                }
            }
        }

        // Points the account at the moved files. Every step can be repeated
        public void switch_over () throws MigrateError {
            deactivate ();
            if (FileUtils.test (paths.image, FileTest.EXISTS) && FileUtils.rename (paths.image, paths.old_image) != 0)
                throw new MigrateError.FAILED ("cannot rename the image: " + Posix.strerror (errno));
            if (FileUtils.test (paths.staging, FileTest.EXISTS)) {
                if (FileUtils.rename (paths.staging, paths.home) != 0)
                    throw new MigrateError.FAILED ("cannot rename the new home: " + Posix.strerror (errno));
                // Only the top folder: everything inside kept its own label
                host.run ({ "restorecon", "-F", paths.home });
            }
            string? storage = null, fstype;
            if (host.has_record (paths)) {
                host.record_storage (paths, out storage, out fstype);
                if (storage == "luks")
                    host.must ({ "homectl", "unregister", paths.user });
            }
            if (!host.has_record (paths))
                host.must ({ "homectl", "adopt", paths.home });
            set_phase ("verify");
        }

        // The first activation completes the adopted record; only then is the empty image deleted
        void verify (string password) throws MigrateError {
            deactivate ();
            if (!host.password_opens (paths.user, password))
                throw new MigrateError.SKIP ("wrong password");
            host.must ({ "homectl", "activate", paths.user }, password);
            deactivate ();
            // The adopted record still says "luks" in its signed part; rewrite it, without the image's size limit
            host.run ({ "homectl", "update", paths.user, "--storage=subvolume", "--disk-size=" }, password);
            FileUtils.unlink (paths.old_image);
            set_phase (null);
        }

        void migrate (string password) throws MigrateError, MoveError {
            var now = phase ();
            if (now == null || now == "moving") {
                say ("state %s".printf (now != null ? "resuming" : "preparing"));
                move (password);
            }
            if (phase () == "switch") {
                say ("state finishing");
                switch_over ();
            }
            if (phase () == "verify") {
                say ("state finishing");
                verify (password);
            }
        }

        // One login: migrates if it should, and ends by saying how it went
        public void serve (string password, Ask ask) {
            try {
                while (true) {
                    try {
                        if (phase () == null)
                            gate ();
                        migrate (password);
                        say ("ok");
                        return;
                    } catch (MigrateError.BLOCKED reason) {
                        // Only a person with the right password is told anything, or gets to choose
                        if (!host.password_opens (paths.user, password)) {
                            say ("skip");
                            return;
                        }
                        say ("ask " + reason.message);
                        if (ask () != "retry") {
                            say ("skip");
                            return;
                        }
                    }
                }
            } catch (MigrateError.SKIP reason) {
                printerr ("%s: %s\n", paths.user, reason.message);
                try {
                    say (started () ? "fail The password is incorrect or the home could not be opened" : "skip");
                } catch (MigrateError e) {
                    say ("skip");
                }
            } catch (MoveError.NO_SPACE e) {
                printerr ("%s: no space: %s\n", paths.user, e.message);
                say ("stopped Not enough free disk space to continue.");
            } catch (Error e) {
                printerr ("%s: %s\n", paths.user, e.message);
                // The details are in the journal (above); the login screen says what matters to the person
                var begun = true;
                try {
                    begun = phase () != null;
                } catch (MigrateError ignored) {
                }
                say (begun ? "stopped Something went wrong. The details are in the system log." : "skip");
            }
        }
    }
}
