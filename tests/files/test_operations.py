"""Guarantees of the operation layer: interruptions, reloads, concurrent writes, full disk.

Synthetic data only, on two filesystems (/tmp and /dev/shm). Faults are injected in the helper
itself or produced for real: SIGKILL, a full tmpfs in a private user namespace, a file held
open, a reload of an offscreen Quickshell.
"""
import contextlib
import errno
import io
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

from test_files import CONFIG, HELPER, HERE, Temporary, files, unseal
from test_drive import Drive

sys.path.insert(0, str(HELPER.parent))
safety, journal = files.safety, files.journal

# files.py with a fault injected before it runs; the detached worker inherits it.
INJECT = """
import os, signal, sys, time
sys.path.insert(0, {directory!r})
import files, safety, journal
{patch}
files.main(sys.argv[1:])
"""
SLOW = """
files.CHUNK = 65536
_add = files.Progress.add
files.Progress.add = lambda self, size: (time.sleep(0.05), _add(self, size))[1]
"""


def until(condition, timeout=20):
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() > deadline:
            raise AssertionError("timed out")
        time.sleep(0.02)


class TwoDisks(Temporary):
    def setUp(self):
        super().setUp()
        self.other = Path(tempfile.mkdtemp(prefix="dotfiles-files-test.", dir="/dev/shm"))
        self.addCleanup(shutil.rmtree, self.other)
        self.addCleanup(unseal, self.other)
        self.assertNotEqual(self.root.stat().st_dev, self.other.stat().st_dev)
        self.journals = [str(self.root / "state"), str(self.root / "runtime")]

    def tree(self, name="source/project"):
        self.make(name + "/a", "A" * 1000)
        self.make(name + "/sub/b", "B")
        (self.root / name / "link").symlink_to("a")
        return self.root / name

    def move(self, source):
        return self.transfer("move", [source], self.other)

    def transfer(self, op, sources, target):
        return self.run_op(op=op, sources=[str(s) for s in sources], target=str(target), policy="ask")

    def names(self, directory):
        return sorted(str(p.relative_to(directory)) for p in directory.rglob("*"))

    def assert_no_temporaries(self):
        for directory in (self.root, self.other):
            self.assertEqual([p for p in directory.rglob(".dotfiles-*")], [])


class Moves(TwoDisks):
    def during(self, action):
        """Run `action` once the copy is published, before the source is checked."""
        real = safety.remove_source

        def raced(*arguments):
            action()
            return real(*arguments)

        return mock.patch.object(safety, "remove_source", raced)

    def test_a_verified_move_removes_the_source(self):
        source = self.tree()
        before = self.names(source)
        self.assertEqual(self.move(source), {"done": 1, "skipped": 0, "errors": [], "drive": False})
        self.assertFalse(source.exists())
        self.assertEqual(self.names(self.other / "project"), before)
        self.assert_no_temporaries()

    def test_hard_links_do_not_look_like_a_concurrent_change(self):
        source = self.tree()
        os.link(source / "a", source / "sub/twin")
        self.assertEqual(self.move(source)["errors"], [])
        self.assertFalse(source.exists())
        self.assertEqual((self.other / "project/sub/twin").read_text(), "A" * 1000)

    def test_any_concurrent_change_keeps_the_whole_source(self):
        def rewrite_same_size_and_date(source):
            info = (source / "a").stat()
            (source / "a").write_text("Z" * 1000)
            os.utime(source / "a", ns=(info.st_atime_ns, info.st_mtime_ns))

        changes = {
            "rewritten": lambda s: (s / "a").write_text("v2"),
            "same size and date": rewrite_same_size_and_date,
            "created": lambda s: (s / "sub/new").write_text("new"),
            "removed": lambda s: (s / "sub/b").unlink(),
            "replaced": lambda s: (os.unlink(s / "a"), (s / "a").write_text("A" * 1000)),
            "relinked": lambda s: (os.unlink(s / "link"), (s / "link").symlink_to("sub")),
        }
        for number, (case, change) in enumerate(changes.items()):
            with self.subTest(case):
                source = self.tree(f"s{number}/project{number}")
                with self.during(lambda: change(source)):
                    answer = self.move(source)
                self.assertIn("copied, but the original remains", answer["errors"][0])
                self.assertTrue(source.is_dir(), "the source is back at its name")
                self.assertTrue((source / "sub").is_dir())
                if case != "removed":
                    self.assertTrue((source / "sub/b").exists())
                self.assertEqual((self.other / f"project{number}/a").read_text(), "A" * 1000)
                self.assert_no_temporaries()

    def test_a_file_open_elsewhere_keeps_the_source(self):
        source = self.tree()
        with open(source / "sub/b", "a") as writer:
            answer = self.move(source)
            writer.write("late")
        self.assertIn("open in another program", answer["errors"][0])
        self.assertEqual((source / "sub/b").read_text(), "Blate")
        self.assertEqual((source / "a").read_text(), "A" * 1000)
        self.assert_no_temporaries()

    def test_a_write_while_the_file_is_read_fails_the_move(self):
        source = self.make("source/f", "x" * 100)
        with mock.patch.object(files.Progress, "add", lambda *_: source.write_text("grown" * 100)):
            answer = self.move(source)
        self.assertIn("changed while being copied", answer["errors"][0])
        self.assertEqual(source.read_text(), "grown" * 100)
        self.assertEqual(list(self.other.iterdir()), [])

    def test_a_copy_that_reads_back_differently_is_refused(self):
        source = self.tree()
        with mock.patch.object(safety, "digest", return_value=b"other"):
            answer = self.move(source)
        self.assertIn("differs", answer["errors"][0])
        self.assertEqual((source / "a").read_text(), "A" * 1000)
        self.assertEqual(list(self.other.iterdir()), [])

    def test_a_failed_write_to_the_device_keeps_the_source(self):
        source = self.tree()
        with mock.patch.object(files.os, "fsync", side_effect=OSError(errno.EIO, "Input/output error")):
            answer = self.move(source)
        self.assertEqual(answer["done"], 0)
        self.assertTrue((source / "a").exists())
        self.assertEqual(list(self.other.iterdir()), [])

    def test_a_vanishing_source_keeps_the_partial_copy(self):
        source = self.tree()
        real = files.copy_entry

        def unplugged(entry, target, progress):
            real(entry, target, progress)
            if entry == str(source):
                shutil.rmtree(source)
                raise OSError(errno.EIO, "Input/output error")

        with mock.patch.object(files, "copy_entry", unplugged):
            answer = self.transfer("copy", [source], self.other)
        self.assertIn("the partial copy is kept in", answer["errors"][0])
        kept = Path(answer["errors"][0].rsplit(" ", 1)[1])
        self.assertEqual((kept / "item/a").read_text(), "A" * 1000)

    def test_one_failure_among_several_items_keeps_that_one_only(self):
        good, bad = self.make("source/good", "g"), self.make("source/bad", "b")
        bad.chmod(0)
        answer = self.transfer("move", [good, bad], self.other)
        self.assertEqual((answer["done"], len(answer["errors"])), (1, 1))
        self.assertFalse(good.exists())
        self.assertTrue(bad.exists())
        self.assertEqual(self.names(self.other), ["good"])

    def test_cancel_after_the_copy_says_the_move_is_incomplete(self):
        source = self.tree()
        with mock.patch.object(safety, "remove_source", side_effect=files.Cancelled):
            answer = self.move(source)
        self.assertEqual(answer["errors"], ["project: copied, but the original remains (cancelled)"])
        self.assertTrue((source / "a").exists())

    def test_cancel_during_the_removal_does_not_cut_it_in_half(self):
        source = self.tree()
        real = os.unlink

        def cancelled(path, *arguments, **options):
            real(path, *arguments, **options)
            if safety.MOVING in str(path):
                os.kill(os.getpid(), signal.SIGTERM)

        previous = signal.signal(signal.SIGTERM, files.cancel)
        self.addCleanup(signal.signal, signal.SIGTERM, previous)
        with mock.patch.object(safety.os, "unlink", cancelled):
            answer = self.move(source)
        self.assertTrue(answer["cancelled"])
        self.assertFalse(source.exists())
        self.assertEqual((self.other / "project/sub/b").read_text(), "B")
        self.assert_no_temporaries()


@unittest.skipUnless(subprocess.run(["unshare", "-Urm", "true"], capture_output=True).returncode == 0,
                     "user namespaces are needed for a full disk")
class FullDisk(TwoDisks):
    def full(self, request, fill=False):
        """files.py with a 2 MiB tmpfs mounted on `small`; returns its answer and what stays."""
        small = self.folder("small")
        script = ('mount -t tmpfs -o size=2m none "$1" || exit 9; '
                  + ('head -c 4M /dev/zero > "$1/fill" 2>/dev/null; ' if fill else "")
                  + 'python3 -B "$2" run; echo; ls -A "$1"')
        done = subprocess.run(["unshare", "-Urm", "sh", "-c", script, "sh", small, HELPER],
                              input=json.dumps(request) + "\n", capture_output=True, text=True, timeout=60)
        lines = [line for line in done.stdout.splitlines() if line]
        at = max(n for n, line in enumerate(lines) if line.startswith('{"result"'))
        return json.loads(lines[at])["result"], lines[at + 1:]

    def test_a_full_destination_keeps_the_source_and_leaves_nothing(self):
        for op in ("copy", "move"):
            source = self.make(f"{op}/big", "x" * (4 << 20))
            answer, left = self.full({"op": op, "sources": [str(source)], "target": str(self.root / "small")})
            self.assertIn("No space left", answer["errors"][0])
            self.assertEqual((answer["done"], left), (0, []))
            self.assertEqual(source.stat().st_size, 4 << 20)

    def test_a_full_state_directory_does_not_block_freeing_space(self):
        source = self.make("source/f", "data")
        answer, _ = self.full({"op": "move", "sources": [str(source)], "target": str(self.other),
                               "job": "full-state", "journal": [str(self.root / "small/state"), self.journals[1]]},
                              fill=True)
        self.assertEqual(answer["errors"], [])
        self.assertEqual((self.other / "f").read_text(), "data")


class Detached(TwoDisks):
    def start(self, request, patch=""):
        request = dict({"job": "job-1", "journal": self.journals, "label": "Moving…"}, **request)
        code = INJECT.format(directory=str(HELPER.parent), patch=patch)
        process = subprocess.Popen([sys.executable, "-B", "-c", code, "run"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        process.stdin.write(json.dumps(request) + "\n")
        process.stdin.close()
        return process

    def helper(self, *arguments):
        done = subprocess.run([sys.executable, "-B", HELPER, *arguments], capture_output=True,
                              text=True, timeout=60)
        return [json.loads(line) for line in done.stdout.splitlines()]

    def follow(self, job="job-1"):
        return self.helper("follow", job, *self.journals)[-1]["result"]

    def jobs(self):
        return self.helper("jobs", *self.journals)[0]["jobs"]

    def record(self):
        try:
            return json.loads((self.root / "state/job-1.json").read_text())
        except OSError:
            return {}

    def big(self):
        source = self.root / "source/big"
        source.parent.mkdir()
        source.write_bytes(os.urandom(3 << 20))
        return source

    def killed(self, request, patch=SLOW):
        """Start, then SIGKILL the worker once it copies: no cleanup of any kind runs."""
        follower = self.start(request, patch)
        until(lambda: self.record().get("progress", {}).get("bytes"))
        os.kill(self.record()["pid"], signal.SIGKILL)
        return json.loads(follower.stdout.read().splitlines()[-1])["result"]

    def test_the_operation_outlives_its_follower(self):
        source = self.big()
        follower = self.start({"op": "move", "sources": [str(source)], "target": str(self.other)}, SLOW)
        until(lambda: self.record().get("pid"))
        follower.kill()
        self.assertTrue(self.jobs()[0]["running"])
        self.assertEqual(self.follow(), {"done": 1, "skipped": 0, "errors": [], "drive": False})
        self.assertFalse(source.exists())
        self.assertEqual((self.other / "big").stat().st_size, 3 << 20)
        self.assertEqual([job["running"] for job in self.jobs()], [False])
        self.helper("ack", "job-1", *self.journals)
        self.assertEqual(self.jobs(), [])
        self.assert_no_temporaries()

    def test_one_long_operation_at_a_time_and_cancel(self):
        source = self.big()
        request = {"op": "copy", "sources": [str(source)], "target": str(self.other)}
        follower = self.start(request, SLOW)
        until(lambda: self.record().get("progress"))
        second = self.start(dict(request, job="job-2"))
        self.assertIn("in progress", second.stdout.read())
        self.helper("ack", "job-1", *self.journals)
        self.assertTrue(self.record(), "a running operation is not forgotten")
        self.helper("cancel", "job-1", *self.journals)
        self.assertTrue(json.loads(follower.stdout.read().splitlines()[-1])["result"]["cancelled"])
        self.assertEqual(list(self.other.iterdir()), [])

    def test_a_killed_worker_is_reported_and_its_redundant_copy_removed(self):
        source = self.big()
        answer = self.killed({"op": "move", "sources": [str(source)], "target": str(self.other)})
        self.assertTrue(answer["interrupted"])
        self.assertIn("Interrupted: Moving (big)", answer["errors"][0])
        self.assertEqual(source.stat().st_size, 3 << 20)
        self.assertEqual(list(self.other.iterdir()), [], "every byte of it was in the source")
        self.assertEqual(self.follow(), answer, "reported until acknowledged")

    def test_a_worker_stopped_without_cancel_reads_as_interrupted(self):
        source = self.big()
        follower = self.start({"op": "copy", "sources": [str(source)], "target": str(self.other)}, SLOW)
        until(lambda: self.record().get("progress", {}).get("bytes"))
        os.kill(self.record()["pid"], signal.SIGTERM)       # What a logout sends.
        answer = json.loads(follower.stdout.read().splitlines()[-1])["result"]
        self.assertTrue(answer["interrupted"])
        self.assertIn("Interrupted:", answer["errors"][0])
        self.assertEqual(list(self.other.iterdir()), [])

    def test_a_partial_copy_that_is_no_longer_redundant_is_kept(self):
        source = self.big()
        follower = self.start({"op": "copy", "sources": [str(source)], "target": str(self.other)}, SLOW)
        until(lambda: any(item.stat().st_size for item in self.other.glob(".dotfiles-partial-*/item")))
        os.kill(self.record()["pid"], signal.SIGSTOP)
        source.write_bytes(b"another content")
        os.kill(self.record()["pid"], signal.SIGKILL)
        answer = json.loads(follower.stdout.read().splitlines()[-1])["result"]
        [staging] = self.other.glob(".dotfiles-partial-*")
        self.assertIn(f"partial copy kept in {staging}", answer["errors"])
        self.assertTrue((staging / "item").stat().st_size)

    def test_a_death_during_the_removal_restores_what_remains(self):
        source = self.tree()
        power_cut = """
_unlink = os.unlink
def unlink(path, *a, **k):
    _unlink(path, *a, **k)
    if safety.MOVING in str(path):
        os.kill(os.getpid(), signal.SIGKILL)
os.unlink = unlink
"""
        follower = self.start({"op": "move", "sources": [str(source)], "target": str(self.other)}, power_cut)
        answer = json.loads(follower.stdout.read().splitlines()[-1])["result"]
        self.assertIn(f"the copy is complete; some originals remain in {source}", answer["errors"])
        self.assertTrue(source.is_dir())
        self.assertEqual(self.names(self.other / "project"), ["a", "link", "sub", "sub/b"])
        self.assert_no_temporaries()

    def test_an_interruption_is_reported_after_a_restart(self):
        """What a logout or a power loss leaves: a record without a result, and nobody alive."""
        os.makedirs(self.journals[0])
        (self.root / "state/job-1.json").write_text(json.dumps(
            {"id": "job-1", "op": "copy", "label": "Copying…", "sources": ["/x/report"], "done": ["a"]}))
        self.assertEqual([job["running"] for job in self.jobs()], [False])
        answer = self.follow()
        self.assertIn("Interrupted: Copying (report)", answer["errors"][0])
        self.assertIn("finished before the interruption: 1 item(s)", answer["errors"])

    def test_a_record_is_private(self):
        source = self.make("source/f")
        self.start({"op": "copy", "sources": [str(source)], "target": str(self.other)}).wait()
        self.assertEqual((self.root / "state").stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.root / "state/job-1.json").stat().st_mode & 0o777, 0o600)


@unittest.skipUnless(shutil.which("quickshell"), "Quickshell is required")
class Shell(TwoDisks):
    def setUp(self):
        super().setUp()
        self.data = self.folder("data")
        self.folder("data/into")
        (self.data / "big").write_bytes(os.urandom(6 << 20))    # About five seconds when slowed.
        self.harness = self.folder("harness")
        shutil.copy(HERE / "operations.qml", self.harness / "shell.qml")
        (self.harness / "src").symlink_to(CONFIG / "src")
        fake = self.folder("bin")
        (fake / "python3").write_text(f"""#!/usr/bin/python3
import os, sys
if sys.argv[-1] != "run":
    os.execv("/usr/bin/python3", ["python3", *sys.argv[1:]])
import time
sys.path.insert(0, {str(HELPER.parent)!r})
import files
{SLOW}
files.main(["run"])
""")
        (fake / "python3").chmod(0o700)
        home = self.folder("home")
        self.environment = dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(self.folder("run")),
                                PATH=f"{fake}:/usr/bin:/bin", TEST_DATA=str(self.data),
                                QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                                DBUS_SESSION_BUS_ADDRESS=f"unix:path={self.root}/no-bus")
        (self.root / "run").chmod(0o700)
        for name in ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE"):
            self.environment.pop(name, None)
        for kind in ("CONFIG", "STATE", "CACHE", "DATA"):
            self.environment[f"XDG_{kind}_HOME"] = str(home / kind.lower())
        self.operations = home / "state/quarto-workbench/files/operations"

    def shell(self, action):
        log = self.root / f"{action}-{time.monotonic_ns()}.log"
        with open(log, "w") as output:
            process = subprocess.Popen(["quickshell", "-p", self.harness], stdout=output,
                                       stderr=subprocess.STDOUT, start_new_session=True,
                                       env=dict(self.environment, ACTION=action))

        def stop():
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGKILL)
            process.wait()

        self.addCleanup(stop)
        return process, lambda: log.read_text(), stop

    def copying(self):
        return any(self.data.glob("into/.dotfiles-partial-*"))

    def complete(self):
        final = self.data / "into/big"
        return final.exists() and final.stat().st_size == 6 << 20

    def records(self):
        return list(self.operations.glob("*.json"))

    def test_a_reload_leaves_the_copy_running_and_follows_it_again(self):
        _, log, _ = self.shell("copy")
        until(self.copying)
        with open(self.harness / "shell.qml", "a") as handle:
            handle.write("// reload\n")
        until(lambda: "Reloading configuration" in log() and "busy=true" in log().split("Reloading configuration")[1])
        until(self.complete)
        until(lambda: "busy=false" in log().split("Reloading configuration")[1])
        until(lambda: not self.records())
        self.assertNotIn("Interrupted", log())

    def test_the_copy_survives_the_shell_and_the_next_one_finds_it(self):
        _, _, stop = self.shell("copy")
        until(self.copying)
        stop()
        _, log, _ = self.shell("watch")
        until(lambda: "busy=true" in log())
        until(self.complete)
        until(lambda: not self.records())

    def test_the_next_shell_reports_an_interrupted_copy_until_dismissed(self):
        _, _, stop = self.shell("copy")
        until(self.copying)
        [record] = self.records()
        until(lambda: json.loads(record.read_text()).get("pid"))
        stop()
        os.kill(json.loads(record.read_text())["pid"], signal.SIGKILL)  # As at logout or power loss.
        for _ in range(2):
            _, log, stop = self.shell("watch")
            until(lambda: "error='Interrupted: Copying (big)" in log())
            stop()
        _, log, _ = self.shell("dismiss")
        until(lambda: not self.records())
        self.assertFalse(self.complete())

    def test_a_new_shell_can_cancel_the_copy_it_found(self):
        _, _, stop = self.shell("copy")
        until(self.copying)
        stop()
        _, log, _ = self.shell("cancel")
        until(lambda: "error='Cancelled'" in log() or not self.records() and not self.copying(), 15)
        self.assertFalse(self.complete())


class DriveMoves(Drive):
    """A move across providers removes the original only once a read-back matches it."""

    def test_an_upload_that_reads_back_differently_keeps_the_original(self):
        for fault, content in (("corrupt-upload", "data"), ("touch-source-upload", "written while being sent")):
            source = self.make(f"local/{fault}", "data")
            self.fault.write_text(fault)
            answer = self.send("move", [source], self.ref())
            self.assertIn("sent, but the original remains", answer["errors"][0], fault)
            self.assertEqual(source.read_text(), content)
        self.assertEqual(list((self.root / "home").rglob("verify-*")), [])

    def test_a_folder_upload_is_compared_file_by_file(self):
        self.make("local/tree/a", "A")
        self.make("local/tree/sub/b", "B")
        self.assertEqual(self.send("move", [self.local / "tree"], self.ref())["errors"], [])
        self.assertFalse((self.local / "tree").exists())
        self.assertEqual((self.remote / "tree/sub/b").read_text(), "B")

    def test_cancel_during_the_read_back_says_the_move_is_incomplete(self):
        drive = files.drive
        source = self.make("local/data", "kept")
        with mock.patch.object(drive, "upload_verified", side_effect=files.Cancelled):
            answer = self.send("move", [source], self.ref())
        self.assertIn("the original remains (cancelled)", answer["errors"][0])
        self.assertEqual(source.read_text(), "kept")

    def test_a_file_edited_on_drive_is_not_trashed(self):
        self.put("doc", "first")
        ref = self.ref("doc")
        self.fault.write_text("change-after-download")
        answer = self.send("move", [ref], self.local)
        self.assertIn("the Drive original remains", answer["errors"][0])
        self.assertEqual((self.local / "doc").read_text(), "first")
        self.assertEqual((self.remote / "doc").read_text(), "edited on Drive meanwhile")
        self.assertEqual(self.leftovers(), [])

    def test_the_cli_does_not_outlive_a_killed_helper(self):
        self.put("big", "x")
        self.fault.write_text("hang-download")
        process = subprocess.Popen([sys.executable, "-IB", HELPER, "run"], stdin=subprocess.PIPE,
                                   stdout=subprocess.DEVNULL, text=True)
        process.stdin.write(json.dumps({"op": "copy", "cli": self.cli, "sources": [self.ref("big")],
                                        "target": str(self.local)}) + "\n")
        process.stdin.close()
        until(lambda: list(self.local.rglob("big")))

        def running():
            return subprocess.run(["pgrep", "-f", f"{self.cli} filesystem download"],
                                  capture_output=True).returncode == 0

        self.assertTrue(running())
        process.kill()
        process.wait()
        until(lambda: not running(), 5)

    def test_only_old_untouched_temporary_copies_are_purged(self):
        for name in ("old", "edited", "recent"):
            self.put(name, name)
            self.assertEqual(self.op("open", sources=[self.ref(name)])["errors"], [])
        root = self.root / "run/dotfiles/drive-open"
        for marker in root.glob("*.downloaded"):
            name = json.loads(marker.read_text())[0]
            if name != "recent":
                os.utime(marker, (0, 0))
            if name == "edited":
                item = marker.with_suffix("") / name
                item.chmod(0o600)
                item.write_text("annotated by the user")
        self.put("next")
        self.op("open", sources=[self.ref("next")])
        self.assertEqual(sorted(p.name for p in root.glob("*/*")), ["edited", "next", "recent"])

    def test_more_than_five_files_say_what_was_left(self):
        for number in range(7):
            self.put(f"f{number}")
        answer = self.op("open", sources=[self.ref(f"f{number}") for number in range(7)])
        self.assertIn("2 more file(s) not opened", answer["errors"][0])


class Regressions(unittest.TestCase):
    """The reproductions of the audit for the defects since fixed: none may be observed again.
    R1 is covered by Detached and Shell above; R12 is still open."""

    def test_audit_reproductions_stay_fixed(self):
        sys.path.insert(0, str(HERE / "audit"))
        import robustness

        printed = io.StringIO()
        with tempfile.TemporaryDirectory(prefix="dotfiles-files-test.") as temporary, \
                tempfile.TemporaryDirectory(prefix="dotfiles-files-test.", dir="/dev/shm") as second, \
                contextlib.redirect_stdout(printed):
            robustness.helper_cases(Path(temporary), Path(second))
            if shutil.which("quickshell"):
                robustness.browser_cases(Path(temporary) / "browser")
        seen = dict(line.split(maxsplit=1) for line in printed.getvalue().splitlines() if line.startswith(("R", "P")))
        expected = ["R2", "R5", "R9"]
        if shutil.which("quickshell"):
            expected += ["R4", "R6", "R7", "R8", "R10", "R11", "P2"]
        for identifier in expected:
            self.assertTrue(seen.get(identifier, "").startswith("not observed"), f"{identifier}: {seen.get(identifier)}")
        self.assertNotIn("ERROR", printed.getvalue())


# The Drive class is only here as a base: its tests run in test_drive.py.
for _name in [name for name in dir(Drive) if name.startswith("test_")]:
    if _name not in DriveMoves.__dict__:
        setattr(DriveMoves, _name, None)
del Drive

if __name__ == "__main__":
    unittest.main()
