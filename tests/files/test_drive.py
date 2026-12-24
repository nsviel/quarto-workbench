"""Proton Drive in Files, with a simulated CLI and synthetic data. No network, no account."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import unittest
from unittest import mock

from test_files import CONFIG, HELPER, HERE, FAKE_COPY, FAKE_PASTE, Temporary, files

drive = files.drive
FAKE_GIO = """#!/bin/sh
[ "$1" = open ] || exec /usr/bin/gio "$@"
printf '%s\\n' "$2" >> "$OPENED"
"""


class Drive(Temporary):
    def setUp(self):
        super().setUp()
        self.remote = self.folder("remote")
        self.local = self.folder("local")
        fake = self.folder("bin")
        shutil.copy(HERE / "fake_proton_drive.py", fake / "proton-drive")
        for name, body in (("wl-copy", FAKE_COPY), ("wl-paste", FAKE_PASTE), ("gio", FAKE_GIO)):
            (fake / name).write_text(body)
        for tool in fake.iterdir():
            tool.chmod(0o700)
        self.cli = str(fake / "proton-drive")
        self.log = self.root / "log"
        self.fault = self.root / "fault"
        environment = {"FAKE_REMOTE": str(self.remote), "FAKE_LOG": str(self.log),
                       "FAKE_FAULT": str(self.fault), "PATH": f"{fake}:/usr/bin:/bin",
                       "CLIP": str(self.root / "clipboard"), "OPENED": str(self.root / "opened"),
                       "HOME": str(self.folder("home")), "XDG_RUNTIME_DIR": str(self.folder("run")),
                       "XDG_DATA_HOME": str(self.folder("home/data"))}
        patcher = mock.patch.dict(os.environ, environment)
        patcher.start()
        self.addCleanup(patcher.stop)

    def put(self, name, content="x"):
        return self.make("remote/" + name, content)

    def ref(self, name=""):
        path = self.remote / name
        if not name:
            return "proton-drive:/my-files"
        number = path.stat().st_ino
        return drive.make("/my-files/v{0:021d}~n{0:021d}".format(number), path.is_dir(), path.name)

    def op(self, op, **request):
        return self.run_op(op=op, cli=self.cli, **request)

    def send(self, op, sources, target, policy="ask"):
        return self.op(op, sources=[str(s) for s in sources], target=str(target), policy=policy)

    def calls(self):
        return [json.loads(line)[1:-1] for line in self.log.read_text().splitlines()]

    def test_references_are_validated(self):
        for ref in ("proton-drive:/", "proton-drive:/my-files/../x", "proton-drive:/trash"):
            self.assertRaises(OSError, drive.parse, ref)
        name = "a #b:%20 é"
        self.assertEqual(drive.parse(drive.make("/my-files", False, name))[2], name)

    def test_upload_conflicts_never_replace(self):
        self.put("report", "remote")
        source = self.make("local/report", "local")
        self.assertEqual(self.send("copy", [source], self.ref())["conflicts"], ["report"])
        self.assertEqual(self.send("copy", [source], self.ref(), "skip")["skipped"], 1)
        self.assertEqual(self.send("copy", [source], self.ref(), "keep")["done"], 1)
        self.assertEqual((self.remote / "report").read_text(), "remote")
        self.assertEqual((self.remote / "report (1)").read_text(), "local")
        strategies = {part for call in self.calls() for part in call}
        self.assertFalse(strategies & {"replace", "remove", "merge", "create-new-revision", "delete", "empty-trash"})

    def test_move_to_drive_trashes_the_original_only_after_a_verified_upload(self):
        source = self.make("local/data", "kept")
        self.fault.write_text("fail-upload")
        answer = self.send("move", [source], self.ref())
        self.assertEqual(answer["done"], 0)
        self.assertNotIn("account@", answer["errors"][0])
        self.assertNotIn("/secret", answer["errors"][0])
        self.assertEqual(source.read_text(), "kept")
        self.fault.unlink()
        self.assertEqual(self.send("move", [source], self.ref())["errors"], [])
        self.assertFalse(source.exists())
        self.assertEqual((self.remote / "data").read_text(), "kept")
        self.assertEqual((self.root / "home/data/Trash/files/data").read_text(), "kept")

    def test_links_and_patterns_are_not_sent(self):
        self.make("local/tree/file")
        (self.local / "tree/link").symlink_to(self.make("secret"))
        answer = self.send("copy", [self.local / "tree", self.make("local/a*b")], self.ref())
        self.assertEqual((answer["done"], len(answer["errors"])), (0, 2))
        self.assertEqual(list(self.remote.iterdir()), [])

    def test_download_is_atomic_and_never_overwrites(self):
        self.put("doc", "remote")
        existing = self.make("local/doc", "local")
        ref = self.ref("doc")
        self.assertEqual(self.send("copy", [ref], self.local)["conflicts"], ["doc"])
        self.send("copy", [ref], self.local, "keep")
        self.assertEqual((existing.read_text(), (self.local / "doc (copy)").read_text()), ("local", "remote"))
        for fault in ("offline", "partial-download", "fail-download"):
            self.fault.write_text(fault)
            answer = self.send("move", [ref], self.folder("other"), "keep")
            self.assertEqual(answer["done"], 0, fault)
            self.assertEqual(list((self.root / "other").iterdir()), [], fault)
            self.assertTrue((self.remote / "doc").exists(), fault)

    def test_move_from_drive_goes_to_the_drive_trash(self):
        self.put("folder/inner", "data")
        answer = self.send("move", [self.ref("folder")], self.local)
        self.assertEqual((answer["errors"], answer["drive"]), ([], True))
        self.assertEqual((self.local / "folder/inner").read_text(), "data")
        self.assertEqual((self.root / "drive-trash/folder/inner").read_text(), "data")
        self.assertEqual(self.leftovers(), [])

    def test_a_failed_drive_trash_keeps_both_copies(self):
        self.put("doc", "data")
        self.fault.write_text("fail-trash")
        self.assertIn("original remains", self.send("move", [self.ref("doc")], self.local)["errors"][0])
        self.assertTrue((self.local / "doc").exists() and (self.remote / "doc").exists())

    def test_cancelling_a_download_leaves_nothing(self):
        self.put("big", "x" * 100)
        self.fault.write_text("hang-download")
        process = subprocess.Popen([sys.executable, "-IB", HELPER, "run"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, text=True)
        process.stdin.write(json.dumps({"op": "copy", "cli": self.cli, "sources": [self.ref("big")],
                                        "target": str(self.local), "policy": "ask"}) + "\n")
        process.stdin.flush()
        deadline = time.monotonic() + 10
        while not list(self.local.rglob("big")) and time.monotonic() < deadline:
            time.sleep(0.05)
        process.send_signal(signal.SIGTERM)
        output, _ = process.communicate(timeout=20)
        self.assertTrue(json.loads(output.splitlines()[-1])["result"]["cancelled"])
        self.assertEqual(list(self.local.iterdir()), [])
        self.assertTrue((self.remote / "big").exists())

    def test_drive_to_drive(self):
        self.put("a", "A")
        self.put("dir/a", "old")
        target = self.ref("dir")
        self.assertEqual(self.send("copy", [self.ref("a")], target)["conflicts"], ["a"])
        self.send("copy", [self.ref("a")], target, "keep")
        self.assertEqual((self.remote / "dir/a (copy)").read_text(), "A")
        self.send("move", [self.ref("a")], target, "keep")
        self.assertEqual((self.remote / "dir/a (copy 2)").read_text(), "A")
        self.assertEqual((self.remote / "dir/a").read_text(), "old")
        self.assertFalse((self.remote / "a").exists())
        self.assertEqual(self.send("move", [self.ref("dir/a")], target)["done"], 0)
        self.send("copy", [self.ref("dir/a")], target)
        self.assertEqual((self.remote / "dir/a (copy 3)").read_text(), "old")
        self.assertIn("into itself", self.send("copy", [target], target, "keep")["errors"][0])

    def test_a_failed_move_restores_the_name(self):
        self.put("a", "A")
        self.put("dir/a", "old")
        self.fault.write_text("fail-move")
        self.assertTrue(self.send("move", [self.ref("a")], self.ref("dir"), "keep")["errors"])
        self.assertEqual((self.remote / "a").read_text(), "A")

    def test_folder_rename_and_trash(self):
        self.put("a")
        self.put("b")
        self.assertEqual(self.op("mkdir", target=self.ref(), name="new")["errors"], [])
        for name in ("a", "-x", "x/y", ""):
            self.assertTrue(self.op("mkdir", target=self.ref(), name=name)["errors"], name)
        self.assertTrue(self.op("rename", sources=[self.ref("a")], target=self.ref(), name="b")["errors"])
        self.assertEqual(self.op("rename", sources=[self.ref("a")], target=self.ref(), name="c")["errors"], [])
        self.assertEqual(self.op("trash", sources=[self.ref("c")])["errors"], [])
        self.assertTrue((self.root / "drive-trash/c").exists())
        self.assertTrue(self.op("trash", sources=[self.ref()])["errors"])

    def test_temporary_opening_is_private_and_read_only(self):
        self.put("note", "text")
        answer = self.op("open", sources=[self.ref("note")])
        self.assertEqual(answer["errors"], [])
        self.assertIn("temporary", answer["notice"])
        opened = Path((self.root / "opened").read_text().strip())
        self.assertTrue(opened.is_relative_to(self.root / "run"))
        self.assertEqual((opened.stat().st_mode & 0o777, opened.parent.stat().st_mode & 0o777), (0o400, 0o700))


if __name__ == "__main__":
    unittest.main()
