"""Extension tools and publication on disposable repositories."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "src/assistant"), str(ROOT / "src/assistant/providers"),
                str(ROOT / "src/workbench/backend")]

import contexts
from extension_agent import Sources


class ExtensionAgentTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.extension = self.root / "extension"
        self.extension.mkdir()
        (self.extension / "style.css").write_text(".brand {color: red;}\n")
        (self.extension / "header.js").write_text('const brand = "red";\n')
        self.git("init", "-q")
        self.git("add", "style.css", "header.js")
        self.git("commit", "-qm", "Introduce the shared color")
        (self.root / "outside.txt").write_text("outside")
        (self.extension / "outside.txt").symlink_to(self.root / "outside.txt")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", self.extension, "-c", "user.name=Fixture",
                                        "-c", "user.email=fixture@example.invalid", *args], text=True)

    def plan(self):
        tools = Sources(self.extension)
        self.assertEqual(tools.call("list_sources", {})["paths"], ["header.js", "style.css"])
        self.assertEqual(len(tools.call("search_sources", {"text": "red"})), 2)
        for name in ("style.css", "header.js"):
            self.assertIn("Introduce the shared color", tools.call("git_history", {"path": name}))
            base = tools.call("read_source", {"path": name})
            tools.call("stage_source", {"path": name, "source": base.replace("red", "blue")})
        tools.call("stage_source", {"path": "notes.md", "source": "Shared color: blue.\n"})
        self.assertTrue(all(result["ok"] for result in tools.call("qualify_sources", {})))
        self.assertEqual(self.git("status", "--porcelain"), "?? outside.txt\n")
        with self.assertRaises(ValueError):
            tools.call("read_source", {"path": "outside.txt"})
        with self.assertRaises(ValueError):
            tools.call("stage_source", {"path": "../outside.txt", "source": "blocked"})
        return tools.changes()

    def test_review_publishes_multiple_edits_and_a_new_file(self):
        plan = self.plan()
        original_head = self.git("rev-parse", "HEAD")
        contexts.apply_extension_plan(self.extension, plan, self.root / "recovery")
        for change in plan:
            self.assertEqual((self.extension / change["path"]).read_text(), change["text"])
        self.assertEqual(self.git("rev-parse", "HEAD"), original_head)
        self.assertEqual((self.root / "outside.txt").read_text(), "outside")

    def test_a_stale_plan_publishes_nothing(self):
        plan = self.plan()
        (self.extension / "style.css").write_text("external edit\n")
        with self.assertRaisesRegex(ValueError, "changed"):
            contexts.apply_extension_plan(self.extension, plan, self.root / "recovery")
        self.assertFalse((self.extension / "notes.md").exists())
        self.assertIn("red", (self.extension / "header.js").read_text())
