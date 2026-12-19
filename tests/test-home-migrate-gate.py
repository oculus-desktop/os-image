#!/usr/bin/python3
"""When a home is migrated, when the person is asked, and what a resumed or refused one does."""
import importlib.machinery
import importlib.util
import io
import os
import sys
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rootfs")
sys.path.insert(0, os.path.join(ROOT, "usr/lib/oculus"))
loader = importlib.machinery.SourceFileLoader("migrate", os.path.join(ROOT, "usr/libexec/oculus-home-migrate"))
migrate = importlib.util.module_from_spec(importlib.util.spec_from_loader("migrate", loader))
loader.exec_module(migrate)


class Gate(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        migrate.STATE = migrate.RUN = self.directory.name
        self.move = migrate.move
        self.saved = {name: getattr(migrate, name) for name in
                      ("record_storage", "run", "system_disk_encrypted", "on_mains_power", "password_opens", "migrate")}
        migrate.record_storage = lambda paths: ("luks", "btrfs")
        migrate.run = lambda *argv, **options: type("Result", (), {"stdout": "btrfs\n", "returncode": 0})()
        migrate.system_disk_encrypted = lambda: True
        migrate.on_mains_power = lambda: True
        migrate.password_opens = lambda user, password: password == "right"
        self.moved = []
        migrate.migrate = lambda user, password, say: self.moved.append(user)
        self.paths = migrate.Paths("ann")
        self.paths.record = os.path.join(self.directory.name, "record")
        open(self.paths.record, "w").close()

    def tearDown(self):
        for name, value in self.saved.items():
            setattr(migrate, name, value)
        self.directory.cleanup()

    def serve(self, *lines):
        paths = self.paths
        original, migrate.Paths = migrate.Paths, lambda user: paths
        try:
            replies = io.StringIO()
            migrate.serve(io.StringIO("".join(line + "\n" for line in lines)), replies)
            return replies.getvalue().splitlines()
        finally:
            migrate.Paths = original

    def test_migrates_when_everything_allows(self):
        self.assertEqual(self.serve("ann", "right"), ["ok"])
        self.assertEqual(self.moved, ["ann"])

    def test_unencrypted_or_already_moved_homes_are_left_alone(self):
        migrate.system_disk_encrypted = lambda: False
        self.assertEqual(self.serve("ann", "right"), ["skip"])
        migrate.system_disk_encrypted = lambda: True
        migrate.record_storage = lambda paths: ("subvolume", None)
        self.assertEqual(self.serve("ann", "right"), ["skip"])
        self.assertEqual(self.moved, [])

    def test_on_battery_the_person_chooses(self):
        migrate.on_mains_power = lambda: False
        self.assertEqual(self.serve("ann", "right", "skip"), ["ask battery", "skip"])
        self.assertEqual(self.moved, [])

    def test_plugging_in_starts_it(self):
        power = iter([False, True])
        migrate.on_mains_power = lambda: next(power)
        self.assertEqual(self.serve("ann", "right", "retry"), ["ask battery", "ok"])

    def test_a_wrong_password_is_asked_nothing(self):
        migrate.on_mains_power = lambda: False
        self.assertEqual(self.serve("ann", "wrong"), ["skip"])

    def test_discard_is_turned_on_before_the_home_is_opened(self):
        calls = []

        def run(*argv, **options):
            calls.append(argv[:2])
            return type("Result", (), {"stdout": "btrfs\n", "returncode": 1})()

        migrate.run = run
        with self.assertRaises(migrate.Skip):  # the stand-in homectl opens nothing
            self.move(self.paths, "right", lambda line: None)
        self.assertLess(calls.index(("homectl", "update")), calls.index(("homectl", "activate")))

    def test_usernames_cannot_be_paths(self):
        self.assertEqual(self.serve("../x", "right"), ["skip"])


if __name__ == "__main__":
    unittest.main()
