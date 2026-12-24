"""File explorer: operations of files.py, then the browser in an offscreen Quickshell.

Everything happens in temporary directories with synthetic data. The clipboard is a fake
wl-copy/wl-paste pair; the trash is the real `gio trash` under an isolated HOME.
"""
import errno
import importlib.util
import io
import contextlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


HERE = Path(__file__).resolve().parent
CONFIG = HERE.parents[1]
HELPER = CONFIG / "src/core/files/files.py"
spec = importlib.util.spec_from_file_location("files", HELPER)
files = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
sys.modules["files"] = files
spec.loader.exec_module(files)

FAKE_COPY = """#!/bin/sh
case $1 in
    --clear) rm -f -- "$CLIP" "$CLIP.type" ;;
    --type) if [ "$2" = text/plain ]; then cat > "$CLIP.text"
            else printf '%s\\n' "$2" > "$CLIP.type"; cat > "$CLIP"; fi ;;
    *) exit 1 ;;
esac
"""
FAKE_PASTE = """#!/bin/sh
[ -f "$CLIP" ] || exit 1
case $1 in
    --list-types) cat -- "$CLIP.type" ;;
    *) cat -- "$CLIP" ;;
esac
"""


def unseal(path):
    for root, directories, _ in os.walk(path):
        for name in directories:
            full = os.path.join(root, name)
            if not os.path.islink(full):
                os.chmod(full, 0o700)


class Temporary(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="dotfiles-files-test."))
        self.addCleanup(shutil.rmtree, self.root)
        self.addCleanup(unseal, self.root)

    def make(self, name, content="x"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def folder(self, name):
        path = self.root / name
        path.mkdir(parents=True, exist_ok=True)
        return path

    def run_op(self, **request):
        with contextlib.redirect_stdout(io.StringIO()):
            return files.run(request)

    def transfer(self, op, sources, target, policy="ask"):
        return self.run_op(op=op, sources=[str(s) for s in sources], target=str(target), policy=policy)

    def leftovers(self):
        return list(self.root.rglob(".dotfiles-partial-*"))


class Operations(Temporary):
    def test_conflicts_change_nothing_then_keep_or_skip(self):
        source = self.make("a/report.tar.gz", "new")
        other = self.make("a/other", "other")
        existing = self.make("b/report.tar.gz", "old")
        target = existing.parent
        for op in ("copy", "move"):
            answer = self.transfer(op, [source, other], target)
            self.assertEqual(answer["conflicts"], ["report.tar.gz"])
            self.assertEqual([p.name for p in target.iterdir()], ["report.tar.gz"])
        self.assertEqual(self.transfer("copy", [source], target, "skip"), {"done": 0, "skipped": 1, "errors": [], "drive": False})
        self.transfer("copy", [source], target, "keep")
        self.transfer("copy", [source], target, "keep")
        self.assertEqual(existing.read_text(), "old")
        self.assertEqual((target / "report (copy).tar.gz").read_text(), "new")
        self.assertEqual((target / "report (copy 2).tar.gz").read_text(), "new")
        self.assertEqual(self.leftovers(), [])

    def test_a_name_created_after_the_question_is_not_overwritten(self):
        source = self.make("a/f", "new")
        target = self.folder("b")
        real = files.copy_entry

        def raced(*arguments):
            real(*arguments)
            (target / "f").write_text("someone else")

        with mock.patch.object(files, "copy_entry", raced):
            answer = self.transfer("copy", [source], target)
        self.assertEqual(len(answer["errors"]), 1)
        self.assertEqual((target / "f").read_text(), "someone else")
        self.assertEqual(self.leftovers(), [])

    def test_two_sources_with_one_name_are_a_conflict(self):
        one, two = self.make("a/f", "1"), self.make("b/f", "2")
        self.assertEqual(self.transfer("copy", [one, two], self.folder("c"))["conflicts"], ["f"])

    def test_folders_keep_links_modes_and_are_never_merged(self):
        self.make("a/tree/inner/file", "data").chmod(0o750)
        (self.root / "a/tree/link").symlink_to("inner/file")
        (self.root / "a/tree/broken").symlink_to("missing")
        (self.root / "a/tree/outside").symlink_to(self.root)
        (self.root / "a/tree/inner").chmod(0o500)
        target = self.folder("b")
        self.assertEqual(self.transfer("copy", [self.root / "a/tree"], target)["errors"], [])
        copy = target / "tree"
        self.assertEqual(os.readlink(copy / "link"), "inner/file")
        self.assertEqual(os.readlink(copy / "broken"), "missing")
        self.assertTrue((copy / "outside").is_symlink())
        self.assertEqual((copy / "inner/file").stat().st_mode & 0o777, 0o750)
        self.assertEqual((copy / "inner").stat().st_mode & 0o777, 0o500)
        self.assertEqual(self.transfer("copy", [self.root / "a/tree"], target)["conflicts"], ["tree"])
        self.assertEqual(self.leftovers(), [])

    def test_a_read_only_folder_is_copied_with_its_mode(self):
        self.make("a/sealed/f")
        (self.root / "a/sealed").chmod(0o500)
        self.assertEqual(self.transfer("copy", [self.root / "a/sealed"], self.folder("b"))["errors"], [])
        self.assertEqual((self.root / "b/sealed").stat().st_mode & 0o777, 0o500)
        self.assertEqual(self.leftovers(), [])

    def test_a_folder_cannot_enter_itself_even_through_a_link(self):
        tree = self.folder("tree/sub").parent
        (self.root / "alias").symlink_to(tree)
        for op in ("copy", "move"):
            for target in (tree / "sub", self.root / "alias"):
                self.assertIn("into itself", self.transfer(op, [tree], target, "keep")["errors"][0])
        self.assertEqual(sorted(p.name for p in tree.iterdir()), ["sub"])

    def test_a_link_is_moved_as_a_link(self):
        data = self.make("data", "kept")
        link = self.root / "link"
        link.symlink_to(data)
        self.transfer("move", [link], self.folder("b"))
        self.assertTrue((self.root / "b/link").is_symlink())
        self.assertEqual(data.read_text(), "kept")

    def test_unreadable_and_special_files_leave_no_partial_copy(self):
        self.make("a/tree/ok")
        self.make("a/tree/secret").chmod(0)
        os.mkfifo(self.root / "a/pipe")
        target = self.folder("b")
        answer = self.transfer("copy", [self.root / "a/tree", self.root / "a/pipe"], target)
        self.assertEqual((answer["done"], len(answer["errors"])), (0, 2))
        self.assertEqual(list(target.iterdir()), [])

    def test_read_only_places_refuse_writes(self):
        source = self.make("locked/f")
        source.parent.chmod(0o500)
        answer = self.transfer("move", [source], self.folder("b"))
        self.assertIn("read-only", answer["errors"][0])
        self.assertTrue(source.exists())
        self.assertEqual(list((self.root / "b").iterdir()), [])
        self.assertTrue(self.transfer("copy", [self.root / "b"], source.parent)["errors"])

    def test_move_across_filesystems_deletes_only_after_a_complete_copy(self):
        real = files.rename_noreplace

        def rename(source, target):
            if ".dotfiles-partial-" not in source:
                raise OSError(errno.EXDEV, "cross-device")
            real(source, target)

        source = self.make("a/tree/f", "data").parent
        with mock.patch.object(files, "rename_noreplace", rename):
            with mock.patch.object(files, "copy_entry", side_effect=OSError(errno.ENOSPC, "No space left")):
                self.assertTrue(self.transfer("move", [source], self.folder("b"))["errors"])
            self.assertEqual((source / "f").read_text(), "data")
            self.assertEqual(self.transfer("move", [source], self.root / "b")["errors"], [])
        self.assertFalse(source.exists())
        self.assertEqual((self.root / "b/tree/f").read_text(), "data")

    def test_move_into_the_same_folder_does_nothing(self):
        source = self.make("f")
        self.assertEqual(self.transfer("move", [source], self.root)["done"], 0)
        self.assertTrue(source.exists())

    def test_names_are_validated_and_never_replaced(self):
        first, second = self.make("first", "1"), self.make("second", "2")
        for name in ("", ".", "..", "a/b"):
            self.assertEqual(self.run_op(op="mkdir", target=str(self.root), name=name)["errors"], ["Invalid name"])
        self.assertTrue(self.run_op(op="rename", sources=[str(first)], name="second")["errors"])
        self.assertTrue(self.run_op(op="mkdir", target=str(self.root), name="first")["errors"])
        self.assertEqual((first.read_text(), second.read_text()), ("1", "2"))

    def test_a_new_file_never_replaces_anything(self):
        existing = self.make("kept", "data")
        (self.root / "dangling").symlink_to("elsewhere")
        self.assertEqual(self.run_op(op="mkfile", target=str(self.root), name=".env.local")["errors"], [])
        self.assertEqual((self.root / ".env.local").read_bytes(), b"")
        for name in ("kept", "dangling", "a/b", ".."):
            self.assertTrue(self.run_op(op="mkfile", target=str(self.root), name=name)["errors"], name)
        self.assertEqual(existing.read_text(), "data")
        self.assertFalse((self.root / "elsewhere").exists())

    def test_a_terminal_opens_only_in_a_readable_folder(self):
        with mock.patch.object(files, "command", return_value="") as command:
            self.assertEqual(self.run_op(op="terminal", target=str(self.root))["errors"], [])
            self.assertEqual(command.call_args.args[0],
                             ["kitty", "--detach", "--start-as=normal", "--directory", str(self.root)])
            self.assertNotIn("QML_IMPORT_PATH", command.call_args.kwargs["env"])
            self.assertTrue(self.run_op(op="terminal", target=str(self.make("plain")))["errors"])
            self.assertEqual(command.call_count, 1)

    def test_zed_and_copied_paths_get_the_names_untouched(self):
        odd = [str(self.make(name)) for name in ("a b.txt", "$(touch nope);'\"", "-n")]
        with mock.patch.object(files, "editor", return_value="/opt/zed"), \
                mock.patch.object(files, "command", return_value="") as command:
            self.assertEqual(self.run_op(op="editor", sources=odd)["errors"], [])
            self.assertEqual(command.call_args.args[0], ["/opt/zed", *odd])
        with mock.patch.object(files.subprocess, "run") as run:
            self.assertEqual(self.run_op(op="text", lines=odd)["errors"], [])
            self.assertEqual(run.call_args.args[0], ["wl-copy", "--type", "text/plain"])
            self.assertEqual(run.call_args.kwargs["input"], "\n".join(odd).encode())
        with mock.patch.object(files, "editor", return_value=None):
            self.assertEqual(self.run_op(op="editor", sources=odd)["errors"], ["Zed is unavailable"])

    def test_only_local_file_urls_are_accepted(self):
        self.assertEqual(files.local_paths(["copy", "https://example.invalid/a", "file://host/a",
                                            "file:///tmp/a%20b%23c"]), ["/tmp/a b#c"])

    def test_cancelling_removes_the_partial_copy(self):
        source = self.root / "big"
        with source.open("wb") as handle:
            handle.truncate(8 << 30)  # Sparse: long to copy, free to create.
        target = self.folder("b")
        process = subprocess.Popen([sys.executable, "-IB", HELPER, "run"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, text=True)
        process.stdin.write(json.dumps({"op": "copy", "sources": [str(source)], "target": str(target)}) + "\n")
        process.stdin.flush()
        self.assertIn("progress", process.stdout.readline())
        process.send_signal(signal.SIGTERM)
        output, _ = process.communicate(timeout=20)
        self.assertTrue(json.loads(output.splitlines()[-1])["result"]["cancelled"])
        self.assertEqual(list(target.iterdir()), [])

    def test_large_directory(self):
        big = self.folder("big")
        for number in range(20000):
            (big / f"f{number}").touch()
        (big / "link").symlink_to("f1")
        start = time.monotonic()
        answer = files.probe(str(big))
        self.assertLess(time.monotonic() - start, 2)
        self.assertEqual(answer["links"], {"link": "link"})


@unittest.skipUnless(shutil.which("quickshell") and shutil.which("gio"), "Quickshell and gio are required")
class Browser(Temporary):
    def environment(self):
        home = self.folder("home")
        fake = self.folder("bin")
        kitty = '#!/bin/sh\nprintf \'%s\\n\' "$*" >> "$KITTY_LOG"\n'
        for name, body in (("wl-copy", FAKE_COPY), ("wl-paste", FAKE_PASTE), ("kitty", kitty),
                           ("zed", '#!/bin/sh\nprintf \'%s\\n\' "$@" >> "$ZED_LOG"\n')):
            (fake / name).write_text(body)
            (fake / name).chmod(0o700)
        environment = dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(self.folder("run")),
                           PATH=f"{fake}:/usr/bin:/bin", CLIP=str(self.root / "clipboard"),
                           KITTY_LOG=str(self.root / "kitty.log"), ZED_LOG=str(self.root / "zed.log"),
                           TEST_DATA=str(self.root / "data"), QT_QPA_PLATFORM="offscreen",
                           QT_QUICK_BACKEND="software",
                           DBUS_SESSION_BUS_ADDRESS=f"unix:path={self.root}/no-bus")
        (self.root / "run").chmod(0o700)
        for name in ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE"):
            environment.pop(name, None)
        for kind in ("CONFIG", "STATE", "CACHE", "DATA"):
            environment[f"XDG_{kind}_HOME"] = str(home / kind.lower())
        return environment

    def test_browser_on_synthetic_data_and_a_read_only_provider(self):
        for name, content in (("file 2", "two"), ("file 10", "ten-ten-ten"), ("a b#c%20?.txt", "odd"),
                              (".hidden", ""), ("dir/file 2", "older"), ("sealed/kept", "")):
            self.make("data/work/" + name, content)
        work = self.root / "data/work"
        (work / "link").symlink_to("file 2")
        (work / "broken").symlink_to("missing")
        (work / "dirlink").symlink_to("dir")
        (work / "sealed").chmod(0o500)
        self.folder("data/denied").chmod(0)
        harness = self.folder("harness")
        shutil.copy(HERE / "shell.qml", harness)
        (harness / "src").symlink_to(CONFIG / "src")
        environment = self.environment()
        preferences = self.make("home/state/quarto-workbench/quickshell/files.json", json.dumps(
            {"location": "/seeded", "favorites": ["/fav"], "showHidden": True, "sortKey": "size"}))

        done = subprocess.run(["quickshell", "-p", harness], env=environment, capture_output=True,
                              text=True, timeout=60)
        self.assertIn("FILES PASS", done.stdout + done.stderr, done.stdout + done.stderr)

        self.assertEqual((work / "file 2").read_text(), "two")
        self.assertEqual((work / "dir/file 2").read_text(), "older")
        self.assertEqual((work / "dir/file 2 (copy)").read_text(), "two")
        self.assertEqual((work / "new/renamed").read_text(), "ten-ten-ten")
        self.assertEqual((work / "new/a b#c%20?.txt").read_text(), "odd")
        self.assertFalse((work / "file 10").exists())
        self.assertFalse((self.root / "clipboard").exists(), "a finished cut empties the clipboard")
        self.assertEqual((work / "new/file 2 (copy)").read_text(), "two", "dragged onto a folder")
        self.assertEqual((work / "new/file 2").read_text(), "two", "another application only copies")
        self.assertEqual((work / "file 2").read_text(), "two", "a cancelled conflict moves nothing")
        self.assertTrue((work / "a b#c%20?.txt").exists() and (work / "dir/a b#c%20?.txt").exists())
        self.assertEqual((self.root / "kitty.log").read_text().splitlines(),
                         [f"--detach --start-as=normal --directory {work}",
                          f"--detach --start-as=normal --directory {work}/dir"])
        self.assertEqual((work / "notes.md").read_text(), "")
        self.assertEqual((self.root / "zed.log").read_text().splitlines(), [f"{work}/a b#c%20?.txt"])
        self.assertEqual((self.root / "clipboard.text").read_text(), f"{work}/dir\n{work}/a b#c%20?.txt")
        saved = json.loads(preferences.read_text())
        self.assertEqual((saved["location"], saved["favorites"], saved["showHidden"]), ("/saved", ["/fav"], False))
        trashed = self.root / "home/data/Trash/files"
        self.assertEqual(sorted(os.listdir(trashed)), ["broken", "doomed", "link"])
        self.assertTrue((trashed / "link").is_symlink())


if __name__ == "__main__":
    unittest.main()
