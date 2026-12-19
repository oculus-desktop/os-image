// SPDX-License-Identifier: GPL-3.0-or-later
// When a home is migrated, when the person is asked, and what a resumed or refused one does.

class Fake : Migrate.Host {
    public string storage = "luks";
    public bool encrypted = true;
    public bool[] power = { true };
    int looked = 0;
    public string[] calls = {};

    public override Migrate.Result run (string[] argv, string? password = null) throws MigrateError {
        calls += argv[0] + " " + argv[1];
        var result = new Migrate.Result ();
        result.status = argv[0] == "homectl" ? 1 : 0;  // the stand-in homectl opens nothing
        return result;
    }

    public override bool password_opens (string user, string password) {
        return password == "right";
    }

    public override void record_storage (Migrate.Paths paths, out string? kind, out string? fstype) {
        kind = storage;
        fstype = "btrfs";
    }

    public override bool has_record (Migrate.Paths paths) {
        return true;
    }

    public override bool on_mains_power () {
        return power[int.min (looked++, power.length - 1)];
    }

    public override string home_filesystem () {
        return "btrfs";
    }

    public override bool system_disk_encrypted () {
        return encrypted;
    }
}

string serve (Fake host, string password, string[] answers = {}) {
    string[] replies = {};
    var next = 0;
    var directory = "/nonexistent-state";
    Migrate.Say say = (line) => { replies += line; };
    var migration = new Migrate.Migration (host, new Migrate.Paths ("ann", directory, directory), say);
    migration.serve (password, () => { return next < answers.length ? answers[next++] : ""; });
    return string.joinv ("|", replies);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/gate/unencrypted-or-moved-homes-are-left-alone", () => {
        var host = new Fake ();
        host.encrypted = false;
        assert_cmpstr (serve (host, "right"), CompareOperator.EQ, "skip");
        host = new Fake ();
        host.storage = "subvolume";
        assert_cmpstr (serve (host, "right"), CompareOperator.EQ, "skip");
    });
    Test.add_func ("/gate/on-battery-the-person-chooses", () => {
        var host = new Fake ();
        host.power = { false };
        assert_cmpstr (serve (host, "right", { "skip" }), CompareOperator.EQ, "ask battery|skip");
    });
    Test.add_func ("/gate/plugging-in-starts-it", () => {
        var host = new Fake ();
        host.power = { false, true };
        // It goes on to open the home, which the stand-in refuses
        assert_cmpstr (serve (host, "right", { "retry" }), CompareOperator.EQ, "ask battery|state preparing|skip");
    });
    Test.add_func ("/gate/a-wrong-password-is-asked-nothing", () => {
        var host = new Fake ();
        host.power = { false };
        assert_cmpstr (serve (host, "wrong"), CompareOperator.EQ, "skip");
    });
    Test.add_func ("/gate/discard-is-on-before-the-home-is-opened", () => {
        var host = new Fake ();
        serve (host, "right");
        var update = -1;
        var activate = -1;
        for (int i = 0; i < host.calls.length; i++) {
            if (host.calls[i] == "homectl update")
                update = i;
            if (host.calls[i] == "homectl activate")
                activate = i;
        }
        assert (update >= 0 && activate > update);
    });
    return Test.run ();
}
