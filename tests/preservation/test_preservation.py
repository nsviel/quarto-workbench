"""Replays of the O.S audit schedules using only disposable files."""
import os
from pathlib import Path
import random
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src/workbench/backend"))
import backend
import project
import qmd

sys.path.insert(0, str(ROOT / "src/files/operations"))
import files
import safety


class Preservation(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def put(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def test_identical_commits_do_not_undo_the_winner(self):
        deck = self.put("a.qmd", "base")
        changes = {deck: ("base", "winner")}
        real = project.write

        def interleave(*args, **kwargs):
            with patch.object(project, "write", real):
                project.commit(changes)
                real(*args, **kwargs)

        with patch.object(project, "write", interleave), self.assertRaises(qmd.EditError):
            project.commit(changes)
        self.assertEqual(deck.read_text(), "winner")
        with self.assertRaises(qmd.EditError):
            project.commit(changes)
        self.assertEqual(deck.read_text(), "winner")

    def test_partial_commit_rolls_back_only_its_own_publication(self):
        real_write = project.write
        for winner_text in ("proposed", "different"):
            with self.subTest(winner_text=winner_text):
                first = self.put("a.qmd", "base")
                second = self.put("b.qmd", "base")
                third = self.put("c.qmd", "base")

                def interleave(path, text, **kwargs):
                    if path == second:
                        self.assertEqual(first.read_text(), "proposed")
                        with patch.object(project, "write", real_write):
                            project.commit({second: ("base", winner_text), third: ("base", "winner")})
                    real_write(path, text, **kwargs)

                with patch.object(project, "write", interleave), self.assertRaises(qmd.EditError):
                    project.commit({first: ("base", "proposed"), second: ("base", "proposed")})
                self.assertEqual(first.read_text(), "base")
                self.assertEqual(second.read_text(), winner_text)
                self.assertEqual(third.read_text(), "winner")

    def test_kill_at_rollback_publication_leaves_recoverable_revisions(self):
        for after_link in (False, True):
            with self.subTest(after_link=after_link):
                course = self.root / str(after_link)
                deck = self.put(f"{after_link}/a.qmd", "base")
                pid = os.fork()
                if pid == 0:
                    try:
                        receipt = []
                        project.write(deck, "published", expected="base", publication=receipt)
                        real_link = os.link

                        def interrupt(*args, **kwargs):
                            if after_link:
                                real_link(*args, **kwargs)
                            os.kill(os.getpid(), signal.SIGKILL)

                        with patch.object(os, "link", interrupt):
                            project.write(deck, "base", expected="published", owner=receipt[0])
                    finally:
                        os._exit(1)

                _, status = os.waitpid(pid, 0)
                self.assertEqual(os.waitstatus_to_exitcode(status), -signal.SIGKILL)
                self.assertEqual(deck.exists(), after_link)
                copies = sorted(course.glob(".qwb-write-*.tmp"))
                self.assertEqual(sorted(copy.read_text() for copy in copies), ["base", "published"])
                for _ in range(2):
                    with patch.object(backend, "emit") as emit:
                        backend.Workbench().command_open(str(course))
                        for copy in copies:
                            emit.assert_any_call("recovery", path=str(copy))

                if not after_link:
                    project.write(deck, "restored")
                with self.assertRaises(FileExistsError):
                    project.write(deck, "another restore")
                self.assertEqual(deck.read_text(), "base" if after_link else "restored")
                self.assertEqual(sorted(copy.read_text() for copy in copies), ["base", "published"])

    def test_partial_rollback_does_not_restore_over_replaced_inode(self):
        first = self.put("a.qmd", "old")
        second = self.put("b.qmd", "old")
        real = project.write
        changes = {first: ("old", "new text"), second: ("old", "b")}

        def write(path, text, **kwargs):
            if path == second:
                replacement = self.put("replacement", "new text")
                os.replace(replacement, first)
                raise OSError("second write failed")
            real(path, text, **kwargs)

        with patch.object(project, "write", write), self.assertRaises(project.RecoveryRequired):
            project.commit(changes)
        self.assertEqual(first.read_text(), "new text")
        self.assertEqual(second.read_text(), "old")
        self.assertEqual(sorted(p.read_text() for p in (self.root / ".qwb-recovery").iterdir()),
                         ["old", "old"])

    def test_rollback_claim_rechecks_the_actual_occupant(self):
        deck = self.put("a.qmd", "base")
        receipt = []
        project.write(deck, "published", expected="base", publication=receipt)
        real = project.rename_at

        def replace_before_claim(*args):
            os.replace(self.put("incoming", "external"), deck)
            real(*args)

        with patch.object(project, "rename_at", replace_before_claim):
            with self.assertRaises(project.RecoveryRequired):
                project.write(deck, "base", expected="published", owner=receipt[0])
        self.assertEqual(deck.read_text(), "external")
        with self.assertRaises(qmd.EditError):
            project.write(deck, "base", expected="published", owner=receipt[0])
        self.assertEqual(deck.read_text(), "external")

    def test_interruption_after_rollback_claim_leaves_both_revisions(self):
        deck = self.put("a.qmd", "base")
        receipt = []
        project.write(deck, "published", expected="base", publication=receipt)
        real = project.rename_at

        def interrupt_after_claim(*args):
            real(*args)
            raise KeyboardInterrupt

        with patch.object(project, "rename_at", interrupt_after_claim):
            with self.assertRaises(project.RecoveryRequired):
                project.write(deck, "base", expected="published", owner=receipt[0])
        self.assertEqual(sorted(p.read_text() for p in self.root.iterdir()), ["base", "published"])

    def test_unsafe_recovery_uses_isolated_state_and_is_reported_on_open(self):
        course = self.root / "course"
        first = self.put("course/a.qmd", "## First")
        second = self.put("course/b.qmd", "## Second")
        outside = self.root / "other"
        outside.mkdir()
        recovery = course / ".qwb-recovery"
        changes = {first: ("## First", "new"), second: ("## Second", "new")}
        with patch.dict(os.environ, XDG_STATE_HOME=str(self.root / "state")):
            fallback = project.recovery_fallback(course)
            for target in (outside, outside / "missing"):
                with self.subTest(target=target):
                    recovery.symlink_to(target)
                    with self.assertRaisesRegex(project.RecoveryRequired, "Before images preserved"):
                        project.History(owner=course).apply(changes, "move")
                    recovery.unlink()
            self.assertEqual(list(outside.iterdir()), [])
            self.assertEqual(sorted(p.read_text() for p in fallback.iterdir()),
                             ["## First", "## First", "## Second", "## Second"])
            with patch.object(backend, "emit") as emit:
                workbench = backend.Workbench()
                workbench.command_open(str(course))
                emit.assert_any_call("recovery", path=str(fallback))

    def test_snapshot_directory_redirect_during_sync_preserves_before_images(self):
        first = self.put("course/a.qmd", "first")
        second = self.put("course/b.qmd", "second")
        course = first.parent
        recovery = course / ".qwb-recovery"
        outside = self.root / "outside"
        outside.mkdir()
        real_sync = os.fsync

        def redirect_after_snapshot_sync(fd):
            real_sync(fd)
            if recovery.is_dir() and not recovery.is_symlink() and list(recovery.iterdir()):
                recovery.rename(course / "displaced")
                recovery.symlink_to(outside)

        with patch.dict(os.environ, XDG_STATE_HOME=str(self.root / "state")):
            fallback = project.recovery_fallback(course)
            with patch.object(os, "fsync", redirect_after_snapshot_sync):
                with self.assertRaises(project.RecoveryRequired):
                    project.commit({first: ("first", "new"), second: ("second", "new")})
            self.assertTrue(recovery.is_symlink())
            self.assertEqual(list(outside.iterdir()), [])
            self.assertEqual(first.read_text(), "first")
            self.assertEqual(second.read_text(), "second")
            self.assertEqual(sorted(copy.read_text() for copy in fallback.iterdir()), ["first", "second"])

    def test_recover_rejects_linked_parent_and_replaced_directory(self):
        outside = self.root / "outside"
        outside.mkdir()
        linked = self.root / "linked"
        linked.symlink_to(outside)
        path = self.root / "a.qmd"
        with self.assertRaises(OSError):
            project.recover(linked / "recovery", path, "before")
        recovery = self.root / "recovery"
        recovery.mkdir()
        real = project.recovery_directory

        def open_directory(directory, create=False):
            fd = real(directory, create=create)
            if create:
                recovery.rename(self.root / "displaced")
                recovery.symlink_to(outside)
            return fd

        with patch.object(project, "recovery_directory", open_directory), self.assertRaises(OSError):
            project.recover(recovery, path, "before")
        self.assertEqual(list(outside.iterdir()), [])

    def test_interrupt_immediately_after_source_publication(self):
        source = self.put("a.qmd", "only slide")
        destination = self.put("b.qmd", "destination")
        changes = {source: ("only slide", ""), destination: ("destination", "destination only slide")}
        if hasattr(project, "exchange"):
            owner, name = project, "exchange"
            target = lambda args: args[-1]
        else:
            owner, name = os, "replace"
            target = lambda args: Path(args[-1]).name
        actual = getattr(owner, name)
        for abrupt in (False, True):
            with self.subTest(abrupt=abrupt):
                source.write_text("only slide")
                destination.write_text("destination")
                pid = os.fork()
                if pid == 0:
                    def interrupt(*args):
                        actual(*args)
                        if target(args) == source.name:
                            if abrupt:
                                os._exit(77)
                            os.kill(os.getpid(), signal.SIGINT)
                    try:
                        with patch.object(owner, name, interrupt):
                            project.commit(changes)
                    except (KeyboardInterrupt, qmd.EditError):
                        os._exit(0)
                    os._exit(1)
                _, status = os.waitpid(pid, 0)
                self.assertIn(os.waitstatus_to_exitcode(status), (0, 77))
                output = subprocess.check_output(
                    [sys.executable, "-c", "import pathlib; print(any(b'only slide' in p.read_bytes() "
                     "for p in pathlib.Path('.').rglob('*') if p.is_file()))"], cwd=self.root)
                self.assertEqual(output.strip(), b"True")

    def test_cooperating_processes_only_accept_one_expected_revision(self):
        deck = self.put("deck.qmd", "base")
        code = """
import sys
import project
try:
    project.write(sys.argv[1], sys.argv[2], expected="base")
except project.EditError:
    raise SystemExit(4)
"""
        env = dict(os.environ, PYTHONPATH=str(Path(project.__file__).parent))
        workers = [subprocess.Popen([sys.executable, "-c", code, str(deck), text], env=env)
                   for text in ("first", "second")]
        self.assertEqual(sorted(worker.wait(timeout=10) for worker in workers), [0, 4])
        self.assertIn(deck.read_text(), ("first", "second"))

    def test_external_revision_at_publication_is_preserved_and_reported(self):
        path = self.put("deck.qmd", "base")
        if hasattr(project, "exchange"):
            owner, name = project, "exchange"
        else:
            owner, name = os, "replace"
        actual = getattr(owner, name)

        def publish(*args):
            path.write_text("external")
            actual(*args)

        with patch.object(owner, name, publish), self.assertRaises(qmd.EditError):
            project.write(path, "pending", expected="base")
        contents = {p.read_text() for p in self.root.iterdir()}
        self.assertIn("external", contents)
        self.assertIn("pending", contents)

    def test_undo_preserves_changed_resource_after_close(self):
        deck = self.put("a.qmd", "before")
        original = self.put("original.png", "original")
        copied = self.root / "copy.png"
        history = project.History(stash=self.root / "stash", owner=self.root)
        history.apply({deck: ("before", "after")}, "transfer", copies={copied: original})
        actual = project.write

        def write(*args, **kwargs):
            actual(*args, **kwargs)
            copied.write_text("external")

        with patch.object(project, "write", write):
            history.step()
        history.close()
        self.assertEqual(copied.read_text(), "external")

    def test_import_never_replaces_a_concurrent_destination(self):
        original = self.put("original.png", "incoming")
        target = self.root / "assets"
        target.mkdir()
        if hasattr(project, "exchange"):
            owner, name = os, "link"
        else:
            owner, name = project.shutil, "copy2"
        actual = getattr(owner, name)

        def publish(*args, **kwargs):
            (target / original.name).write_text("unrelated")
            return actual(*args, **kwargs)

        with patch.object(owner, name, publish), self.assertRaises(OSError):
            project.import_files([original], target)
        self.assertEqual((target / original.name).read_text(), "unrelated")

    def test_dangling_link_does_not_redirect_import(self):
        original = self.put("original.png", "incoming")
        target = self.root / "assets"
        target.mkdir()
        (target / original.name).symlink_to("../outside")
        with self.assertRaises(qmd.EditError):
            project.import_files([original], target)
        self.assertFalse((self.root / "outside").exists())

    def test_cross_device_destination_replacement_leaves_original(self):
        source = self.put("original", "only copy")
        target = self.root / "assets"
        target.mkdir()
        actual = files.publish_copy

        def publish(*args, **kwargs):
            result = actual(*args, **kwargs)
            Path(result).write_text("unexpected")
            return result

        with patch.object(files, "publish_copy", publish), self.assertRaises(safety.Uncertain):
            files.move_across(str(source), str(target), [source.name], files.Progress())
        self.assertEqual(source.read_text(), "only copy")
        self.assertEqual((target / source.name).read_text(), "unexpected")

    def test_stale_range_cannot_move_to_identical_text_on_another_slide(self):
        deck = self.put("deck.qmd", "## A\n\nsame\n\n## B\n\nsame\n")
        workbench = backend.Workbench()
        workbench.refresh(deck)
        deck.write_text("## A\n\nexternal\n\n## B\n\nsame\n")
        with patch.object(backend, "STATE", self.root / "state"), patch.object(backend, "emit") as emit:
            workbench.command_edit(str(deck), 2, "same\n", "pending\n")
        self.assertEqual(deck.read_text(), "## A\n\nexternal\n\n## B\n\nsame\n")
        recovery = next(call.kwargs["recovery"] for call in emit.call_args_list if call.args == ("conflict",))
        self.assertEqual(Path(recovery).read_text(), "pending\n")

    def test_random_reorder_undo_redo(self):
        randomizer = random.Random(98)
        initial = "".join(f"## Slide{i}\n\ncontent{i}\n\n" for i in range(20))
        deck = self.put("deck.qmd", initial)
        current = initial
        history = project.History(limit=201, owner=self.root)
        for _ in range(200):
            document = qmd.parse(current)
            slides = [node.id for node in document.root.walk() if node.kind == "slide"]
            first, second = randomizer.sample(slides, 2)
            updated, _ = qmd.move(document, [first], second, randomizer.choice(("before", "after")))
            self.assertCountEqual(current.split(), updated.split())
            history.apply({deck: (current, updated)}, "move")
            current = updated
        final_hash = project.digest(deck)
        while history.done:
            history.step()
        self.assertEqual(deck.read_text(), initial)
        while history.undone:
            history.step(redo=True)
        self.assertEqual(project.digest(deck), final_hash)
