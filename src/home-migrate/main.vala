// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Oculus Desktop Project
//
//   oculus-home-migrate --connection   serve one login on the socket given as stdin (oculus-home-migrate@.service)
//   oculus-home-migrate --recover      at boot: finish a switch-over an interruption left half done
//   oculus-home-migrate --move SOURCE TARGET JOURNAL [BATCH_MIB DIE_AFTER]   only move files (tests)

const string STATE = "/var/lib/oculus/home-migrate";
const string RUN = "/run/oculus-home-migrate";

bool valid_user (string user) {
    return Regex.match_simple ("^[a-z][-a-z0-9_]{0,30}\\z", user);
}

string read_line () {
    var line = new StringBuilder ();
    char c = 0;
    // A byte at a time: nothing past the line may be taken from the socket
    while (Posix.read (0, &c, 1) == 1 && c != '\n')
        line.append_c (c);
    return line.str;
}

void serve () {
    Migrate.Say say = (line) => {
        var text = line + "\n";
        // If the login screen went away this fails, and the work carries on
        Posix.write (1, text, text.length);
    };
    var user = read_line ();
    var password = read_line ();
    if (!valid_user (user)) {
        say ("skip");
        return;
    }
    var migration = new Migrate.Migration (new Migrate.Host (), new Migrate.Paths (user, STATE, RUN), say);
    if (Sys.hold_lock (RUN + "/lock") < 0) {
        var begun = FileUtils.test (migration.paths.state, FileTest.EXISTS);
        say (begun ? "fail Another home folder is being migrated" : "skip");
        return;
    }
    migration.serve (password, () => { return read_line (); });
}

void recover () throws Error {
    var dir = Dir.open (STATE);
    unowned string? name;
    Migrate.Say quiet = (line) => {};
    while ((name = dir.read_name ()) != null) {
        if (!name.has_suffix (".json") || !valid_user (name.slice (0, -5)))
            continue;
        var migration = new Migrate.Migration (new Migrate.Host (),
                                               new Migrate.Paths (name.slice (0, -5), STATE, RUN), quiet);
        if (migration.phase () == "switch")
            migration.switch_over ();
    }
}

int main (string[] args) {
    Posix.umask (077);
    Process.signal (ProcessSignal.PIPE, (s) => {});
    try {
        if (args.length >= 5 && args[1] == "--move") {
            var mover = new Move.Mover (args[2], args[3], args[4], { ".identity", ".identity-blob" });
            if (args.length >= 7) {
                mover.batch_max = int64.parse (args[5]) * 1024 * 1024;
                mover.die_after = int.parse (args[6]);
            }
            mover.run ((done, total) => {
                if (Environment.get_variable ("OCULUS_MOVE_PROGRESS") != null)
                    print ("progress %s %s\n", done.to_string (), total.to_string ());
            });
            return 0;
        }
        if (args.length != 2 || (args[1] != "--connection" && args[1] != "--recover")) {
            printerr ("usage: oculus-home-migrate --connection|--recover\n");
            return 1;
        }
        DirUtils.create_with_parents (STATE, 0755);
        FileUtils.chmod (STATE, 0755);
        new Migrate.Host ().run ({ "restorecon", "-RF", STATE });
        DirUtils.create_with_parents (RUN, 0700);
        if (args[1] == "--recover")
            recover ();
        else
            serve ();
    } catch (Error e) {
        printerr ("%s\n", e.message);
        return 1;
    }
    return 0;
}
