#!/usr/bin/env python3
"""Drive the real Workbench window offscreen on synthetic courses, or on a copy of a real project.

Needs q2, chromium and Quickshell. Everything (configuration copy, XDG directories, courses) lives in
a temporary directory, one per scenario. `--plugins DIR` loads the built plugins: without it the window
is degraded and qualifies nothing.

    run.py --plugins DIR                         every scenario (profile `full`)
    run.py --plugins DIR --profile smoke         startup, first render, save, undo
    run.py --plugins DIR --only columns,quiz     the scenarios named (`--list`)
    run.py --plugins DIR --project FOLDER        a copy of a real project; FOLDER is only read

Profiles and selections add up. A successful run takes no screenshot unless a directory for them is
given; a failure keeps its traceback and log in a directory whose path is printed.
"""

import argparse
import concurrent.futures
import hashlib
import inspect
import json
import os
import re
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import traceback
import zlib

CONFIG = Path(__file__).resolve().parents[3]
# Between two looks at a condition.
POLL = 0.05
# The parameter types of the functions of the test shell, for the arguments sent to them.
SIGNATURES = {name: [part.split(":")[1].strip() for part in parameters.split(",") if part]
              for name, parameters in re.findall(r"(?m)^ {8}function (\w+)\(([^)]*)\)",
                                                 Path(__file__).with_name("shell.qml").read_text())}
CONVERT = {"int": int, "real": float, "bool": lambda value: str(value).lower() == "true", "string": str}

DECK = """---
format: revealjs
---

## Welcome

<!-- BLOC: Intro -->

## Alpha

first text

## Beta {.center}

![](content/image/pixel.png)

<!-- /BLOC -->

<!-- BLOC: Second -->

## Gamma

third

## {.center}

[Untitled slide]{.fragment}

<!-- /BLOC -->
"""


def png(path):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = (b"\0" + b"\x3a\x9d\xe9" * 64) * 36
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 36, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


class Session:
    def __init__(self, directory, plugins, native_wheel=False):
        self.directory = directory
        config = directory / "config"
        config.mkdir()
        shutil.copy(Path(__file__).with_name("shell.qml"), config / "shell.qml")
        # Linked, not copied: the workers resolve the repository libraries from their real location.
        (config / "src").symlink_to(CONFIG / "src")
        course = directory / "courses/Synthetic"
        for name in ("CM1", "CM2"):
            lecture = course / "CM" / name
            (lecture / "content/image").mkdir(parents=True)
            (lecture / "_quarto.yml").write_text("project:\n  type: default\n  output-dir: dist\n")
            (lecture / "index.qmd").write_text(DECK if name == "CM1" else "---\nformat: revealjs\n---\n\n## Delta\n\nd\n")
        png(course / "CM/CM1/content/image/pixel.png")
        (course / "CM/CM1/content/image/drawing.svg").write_text(
            '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><path d="M0 0L200 100" '
            'stroke="black" stroke-width="4"/></svg>')
        (course / "CM/CM1/content/data.csv").write_text("a,b\n1,2\n")
        (course / "CM/CM1/content/dot.gif").write_bytes(
            b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x00\x00\x00\x00\x00"
            b",\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;")
        (course / "CM/CM1/content/notes.pdf").write_bytes(
            b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj "
            b"3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]>>endobj trailer<</Root 1 0 R>>\n%%EOF\n")
        self.first = course / "CM/CM1/index.qmd"
        self.second = course / "CM/CM2/index.qmd"
        runtime = directory / "run"
        runtime.mkdir(mode=0o700)
        # An empty home: no provider login, so a question never leaves the machine.
        (directory / "home").mkdir(mode=0o700)
        self.env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                        HOME=str(directory / "home"), SHELL="/bin/sh",
                        XDG_RUNTIME_DIR=str(runtime), XDG_CONFIG_HOME=str(directory / "xdg/config"),
                        XDG_STATE_HOME=str(directory / "xdg/state"), XDG_DATA_HOME=str(directory / "xdg/data"), XDG_CACHE_HOME=str(directory / "xdg/cache"))
        # Nor the provider folders of the account, which would bring its logins back.
        for name in ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "CLAUDE_CONFIG_DIR", "CODEX_HOME"):
            self.env.pop(name, None)
        if plugins:
            self.env["QML_IMPORT_PATH"] = plugins
        if native_wheel:
            self.env["QML_IMPORT_PATH"] = f"{build_wheel_input(directory)}:{plugins}"
            self.env["QWB_WHEEL_TRACE"] = "1"
            self.env["QML_DISABLE_DISK_CACHE"] = "1"
        self.path = str(config / "shell.qml")
        self.socket = runtime / "test.sock"
        self.env["QWB_TEST_SOCKET"] = str(self.socket)
        self.channel = None
        self.log = (directory / "quickshell.log").open("w")
        self.course = course
        self.launches = self.grabs = 0
        self.start()

    def start(self):
        self.launches += 1
        self.hang_up()
        self.socket.unlink(missing_ok=True)
        self.process = subprocess.Popen(["qs", "-p", self.path], env=self.env, stdout=self.log, stderr=self.log)

    def restart(self):
        self.process.terminate()
        self.process.wait(10)
        self.gone()
        self.start()

    def call(self, function, *arguments):
        """A function of the test shell. RuntimeError when the window is not there or it raises."""
        types = SIGNATURES[function]
        assert len(types) == len(arguments), (function, types, arguments)
        request = [function, [CONVERT[kind](value) for kind, value in zip(types, arguments)]]
        try:
            if not self.channel:
                connection = socket.socket(socket.AF_UNIX)
                connection.settimeout(10)
                connection.connect(str(self.socket))
                self.channel = connection.makefile("rwb")
                connection.close()      # the file keeps it open
            self.channel.write(json.dumps(request).encode() + b"\n")
            self.channel.flush()
            line = self.channel.readline()
        except OSError as error:
            self.hang_up()
            raise RuntimeError(f"{function}: {error}") from error
        if not line.endswith(b"\n"):
            self.hang_up()
            raise RuntimeError(f"{function}: the window closed the channel")
        reply = json.loads(line)
        if "error" in reply:
            raise RuntimeError(f"{function}: {reply['error']}")
        result = reply["result"]
        return result if isinstance(result, str) else "" if result is None else json.dumps(result)

    def hang_up(self):
        if self.channel:
            try:
                self.channel.close()
            except OSError:
                pass
            self.channel = None

    def state(self):
        return json.loads(self.call("state"))

    def wait(self, condition, what, timeout=40):
        end = time.monotonic() + timeout
        last = None
        while time.monotonic() < end:
            if self.process.poll() is not None:
                break
            try:
                last = self.state()
                if condition(last):
                    return last
            except (RuntimeError, ValueError, subprocess.TimeoutExpired):
                pass
            time.sleep(POLL)
        summary = {key: value for key, value in (last or {}).items() if key != "tree"}
        raise AssertionError(f"timeout: {what}\n{json.dumps(summary, ensure_ascii=False)}\n"
                             + (self.directory / "quickshell.log").read_text()[-3000:])

    def until(self, condition, what, timeout=20, detail=None):
        """Poll `condition` until it gives something true; `detail` tells a failure."""
        end = time.monotonic() + timeout
        while not (value := condition()):
            assert time.monotonic() < end, (what, detail() if detail else value)
            time.sleep(POLL)
        return value

    def stable(self, read, timeout=10):
        """What `read` gives once two looks agree: for what the interface lays out at its next frame,
        not for what waits on the backend."""
        end = time.monotonic() + timeout
        previous = read()
        while True:
            time.sleep(POLL)
            value = read()
            if value == previous:
                return value
            assert time.monotonic() < end, ("never settled", previous, value)
            previous = value

    def settle(self):
        """The layout once it stops moving."""
        return self.stable(lambda: self.call("geometry"))

    def quiet(self, seconds):
        """Time given to something that must not happen, or to a delay of the application itself
        (double click, undo grouping) that shows nothing to wait for. Not for synchronisation."""
        time.sleep(seconds)

    def accepted(self, function, *arguments):
        """Ask for a pointer action until its target is there."""
        self.until(lambda: self.call(function, *arguments).strip() == "true", (function, *arguments), 10)

    def persisted(self):
        """What the window remembers is on disk: it is written a while after it changes."""
        state = self.directory / "xdg/state/quarto-workbench/quickshell/workbench/state.json"
        self.until(lambda: state.is_file() and json.loads(state.read_text()) == json.loads(self.call("persisted")),
                   "state written", 10)

    def gone(self):
        """The backend sees the closed pipe and stops its browser."""
        self.until(lambda: not self.leftovers(), "processes left behind", 15, self.leftovers)

    def close(self):
        self.process.terminate()
        try:
            self.process.wait(10)
        except subprocess.TimeoutExpired:
            print(f"warning: the window did not stop when asked, killed ({self.directory.name})")
            self.process.kill()
        self.hang_up()
        self.log.close()
        self.gone()

    def grab(self, path):
        """A screenshot, on disk when this returns. Only taken when asked for, or on a failure."""
        self.call("grab", path)
        self.stable(lambda: path.stat().st_size if path.is_file() else time.monotonic())
        self.grabs += 1

    def warnings(self):
        lines = (self.directory / "quickshell.log").read_text().splitlines()
        return sorted({line for line in lines if "WARN" in line and "src/" in line})

    def leftovers(self):
        found = []
        for entry in Path("/proc").iterdir():
            if not entry.name.isdigit() or int(entry.name) == os.getpid():
                continue
            try:
                line = (entry / "cmdline").read_bytes()
            except OSError:
                continue
            if str(self.directory).encode() in line:
                found.append(int(entry.name))
        return found


def titles(state):
    return [row[1] for row in state["rows"] if row[0] in ("slide", "block")]


def choose(session, label):
    """Another presentation, from the selector of the top bar."""
    assert session.call("click", "Presentation").strip() == "true", "selector"
    session.accepted("choosePresentation", label)


def opened(session):
    """Open the synthetic course: structure, selection and first render as expected."""
    session.call("openFolder", session.course)
    state = session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 4, "first render and thumbnails")
    assert titles(state) == ["Welcome", "Intro", "Alpha", "Beta", "Second", "Gamma", "Untitled slide"], titles(state)
    kinds = [(row[0], row[1]) for row in state["rows"]]
    assert kinds[kinds.index(("cover", "Cover")) + 1] == ("slide", "Welcome"), kinds
    assert state["editor"] == "## Welcome\n", repr(state["editor"])
    assert not state["notice"], state["notice"]
    return state


def smoke_scenario(session):
    """The window starts empty, opens a course, renders it, saves what is typed and undoes it."""
    session.wait(lambda s: True, "empty window")
    state = session.state()
    assert not state["rows"] and not state["doc"], state["rows"]
    original = session.first.read_text()
    opened(session)
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    surfaces = json.loads(session.call("surfaceHierarchy"))
    assert surfaces == {"bar": "#191919", "left": "#0c0c0c", "work": "#141516",
                        "overview": "#141516", "tools": "#0c0c0c", "separator": "#262626", "thickness": 1,
                        "previewInWork": True, "workspaceInWork": True, "toolsInSide": True}, surfaces
    appearance = json.loads(session.call("qmdAppearance"))
    assert not appearance["headerPresent"], appearance
    assert appearance["sourceTop"] == appearance["gutterTop"] == appearance["foldMarginTop"] == 12, appearance
    assert appearance["sourceBackground"] == "#101112", appearance
    assert appearance["sourceFont"] == "JetBrainsMono Nerd Font Mono", appearance
    assert appearance["status"] == "Saved" and appearance["statusFont"] == "Adwaita Sans", appearance
    session.call("resize", 720)
    session.until(lambda: json.loads(session.call("qmdAppearance"))["controlsFit"],
                  "preview controls fit at minimum width", 5, lambda: session.call("qmdAppearance"))
    assert not appearance["renderControls"] and not appearance["expandPreview"], appearance
    session.call("resize", 1500)
    session.accepted("click", "qmdSource")
    session.call("keyWith", ord("F"), 0x04000000)
    assert session.call("controlGeometry", "qmdSearch").strip(), "Ctrl+F opens find and replace"
    session.call("key", 0x01000000)
    assert not session.call("controlGeometry", "qmdSearch").strip(), "Escape closes find and replace"
    session.call("cursor", 0)
    session.call("type", "typed ")
    session.wait(lambda s: not s["dirty"] and not s["inFlight"]
                 and "typed ## Alpha" in session.first.read_text(), "autosave")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["render"] == "ok", "undo of typing")


def main_scenario(session, shots=None):
    """Editing, the pointer, the dock and what a restart brings back, in one window."""
    def shot(name):
        if shots:
            session.grab(shots / f"{name}.png")

    original = session.first.read_text()
    # Nothing is opened until a folder is chosen.
    session.quiet(2)
    state = session.wait(lambda s: True, "empty window")
    assert not state["rows"] and not state["doc"], state["rows"]
    shot("0-empty")
    session.call("pickFolder")
    shot("0-picker")
    session.call("key", "16777216")      # Escape closes the picker.
    opened(session)
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    shot("1-open")
    # The header names the folder by its two last levels and opens the picker.
    label = json.loads(session.call("nameState", "folderLabel"))["text"]
    assert label == f"{session.course.parent.name} / {session.course.name}", label
    assert session.call("click", "folderButton").strip() == "true", "folder button"
    end = time.monotonic() + 10
    while session.call("picker").strip() == "null":
        assert time.monotonic() < end, "picker from the header"
        time.sleep(POLL)
    session.call("key", 0x01000000)     # Qt.Key_Escape
    while session.call("picker").strip() != "null":
        assert time.monotonic() < end, "picker closed"
        time.sleep(POLL)

    # Typing is saved, rendered and undone.
    session.call("type", "typed ")
    assert json.loads(session.call("status"))["render"] in ("Outdated", "Rendering"), session.call("status")
    state = session.wait(lambda s: not s["dirty"] and not s["inFlight"]
                         and "typed ## Alpha" in session.first.read_text(), "autosave")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["editor"].startswith("## Alpha"),
                 "undo of typing")

    # A structural edit, then its undo, byte for byte.
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "selection")
    session.call("shift", "1")
    state = session.wait(lambda s: titles(s)[2:4] == ["Beta", "Alpha"], "move down")
    assert session.first.read_text().index("## Beta") < session.first.read_text().index("## Alpha")
    shot("2-moved")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo of the move")

    # A block moves into another lecture with the image it needs.
    session.call("select", "Intro", "single")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro -->"), "block selection")
    session.call("operate", "move", json.dumps({"dstDoc": str(session.second), "target": "doc", "where": "after"}))
    session.wait(lambda s: s["doc"] == str(session.second) and "Alpha" in titles(s), "cross-lecture move")
    assert "## Alpha" in session.second.read_text() and "## Alpha" not in session.first.read_text()
    assert (session.second.parent / "content/image/pixel.png").is_file()
    state = session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 3, "render of the destination")
    shot("3-transferred")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and "Alpha" not in session.second.read_text(),
                 "undo of the transfer")

    # Drag and drop, within a lecture and as a copy.
    choose(session, "CM1")
    session.wait(lambda s: s["doc"] == str(session.first), "back to the first lecture")
    session.call("drag", "Gamma", "Alpha", "0.2", "false")
    session.wait(lambda s: titles(s)[1:4] == ["Intro", "Gamma", "Alpha"], "drag before a slide")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo of the drag")
    session.call("drag", "Alpha", "Gamma", "0.8", "true")
    session.wait(lambda s: titles(s).count("Alpha") == 2, "copy by drag")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo of the copy")

    # Completion, search and replace, resource insertion.
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "selection")
    assert "vgap" not in session.call("complete", "{{< vid")
    session.call("accept", "0")
    session.wait(lambda s: "{{< video >}}" in s["editor"], "shortcode completion")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["editor"].startswith("## Alpha"), "undo")
    session.call("replaceAll", "first", "second")
    session.wait(lambda s: "second text" in session.first.read_text(), "replace all")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["editor"].startswith("## Alpha"), "undo")
    session.call("resource", session.first.parent / "content/image/pixel.png")
    session.wait(lambda s: "![](content/image/pixel.png){width=100%}## Alpha" in session.first.read_text(), "resource markup")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["editor"].startswith("## Alpha"), "undo")

    # A reviewed proposal replaces the slide and can be undone.
    session.call("propose", "## Alpha\n\nrewritten\n")
    session.wait(lambda s: "rewritten" in session.first.read_text() and "rewritten" in s["editor"], "proposal")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo of the proposal")

    # A slide inserted above from outside does not move the selection to another slide.
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "selection")
    session.first.write_text(original.replace("## Welcome", "## Welcome\n\n## Inserted"))
    session.wait(lambda s: "Inserted" in titles(s) and s["editor"].startswith("## Gamma"), "selection followed")
    session.first.write_text(original)
    session.wait(lambda s: "Inserted" not in titles(s) and s["editor"].startswith("## Gamma"), "followed back")

    # The question reaches the isolated assistant worker, which stops for lack of a login.
    session.call("ask", "shorten this slide")
    state = session.wait(lambda s: s["reply"], "assistant reply", 60)
    assert any(word in state["reply"] for word in ("authentication", "login", "missing")), state["reply"]
    assert session.first.read_text() == original

    pointer(session, shot)
    dock(session, shot)

    # A change made elsewhere is picked up, and a compile error opens the log.
    session.first.write_text(original.replace("third", "changed outside"))
    session.call("editorRowMenu", "Welcome")
    session.accepted("pick", "Edit entire presentation")
    session.wait(lambda s: s["doc"] == str(session.first) and "changed outside" in s["editor"], "external change")
    # A compile error is counted where it is, and leaves the layout alone.
    session.call("showAssistant", "1")
    session.call("toggleDock")
    before = session.wait(lambda s: not s["dock"]["open"], "folded dock")["dock"]
    session.first.write_text("---\nformat: [revealjs\n---\n\n## Broken\n")
    state = session.wait(lambda s: s["render"] == "error", "compile error")
    assert state["thumbs"] >= 5, "the last thumbnails stay after an error"
    status = json.loads(session.call("status"))
    assert status["render"] == "Error" and not status["notice"].startswith("Render failed"), status
    assert state["dock"] == before and state["diagnostics"]["errors"] == [1, 0], (before, state)
    shot("4-error")
    session.first.write_text(original)
    session.wait(lambda s: s["render"] == "ok", "recovery")
    # The toolbar: Overview keeps the structure alone, Edit brings the layout back as it was.
    def press(label):
        assert session.call("click", label).strip() == "true", label
        session.settle()
        return json.loads(session.call("widths")), json.loads(session.call("status"))

    def centred():
        left, width, window = json.loads(session.call("modeSwitch"))
        assert abs(left + width / 2 - window / 2) <= 1, (left, width, window)
        return left, width

    edit_widths = press("Editor")[0]
    switch = centred()
    session.call("showAssistant", "1")
    session.call("mark")
    press("Overview (Ctrl+Shift+O)")
    shown = session.state()["layout"]
    assert shown["overview"] and not shown["editor"] and shown["preview"], shown
    assert not shown["resources"] and shown["dockWidth"] and not json.loads(session.call("widths"))["tree"], shown
    shot("5-overview")
    assert centred() == switch, "the switch stays where it is in both modes"
    assert press("Editor")[0] == edit_widths
    press("Editor")
    for side in ("Structure", "Tools"):
        assert press(side)[0] != edit_widths
        shot("5-without-" + side.lower())
        assert press(side)[0] == edit_widths
    assert session.call("same").strip() == "true", "a pane or a session was created again"

    # The window comes back where it was left: selection, layout, folds and active tab.
    session.call("set", "overview", "false")
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "last selection")
    session.call("showTerminal", "0")
    session.call("set", "dockShare", "0.4")
    session.call("set", "structureShare", "0.25")
    session.call("set", "toolsShare", "0.3")
    session.call("set", "editorShare", "0.3")
    session.settle()
    session.persisted()
    kept = json.loads(session.call("widths"))
    session.restart()
    state = session.wait(lambda s: s["editor"].startswith("## Gamma") and s["doc"] == str(session.first)
                         and s["dock"]["terminals"] == 1, "restored session")
    assert state["dock"]["kind"] == "terminal" and state["dock"]["open"] and not state["dock"]["maximized"], state["dock"]
    assert json.loads(session.call("widths")) == kept, (kept, session.call("widths"))
    assert state["layout"]["resources"] > 60 and state["layout"]["preview"] > 60, state["layout"]
    shot("7-restored")

    # Folded and on the log, then maximised: both come back too.
    for expected, actions in (("folded", [("showAssistant", "1"), ("showLog",), ("toggleDock",)]),
                              ("maximized", [("maximizeDock", "true")]),
                              ("sides", [("set", "structureOpen", "false"), ("set", "toolsOpen", "false"),
                                         ("maximizePane", "editor"), ("set", "overviewAssistantOpen", "false"),
                                         ("set", "overview", "true")]),
                              ("shared", [("set", "structureOpen", "true"), ("set", "toolsOpen", "true"),
                                          ("set", "overview", "false"), ("maximizePane", "editor"),
                                          ("maximizeDock", "false"),
                                          ("set", "dockOpen", "true"),
                                          ("set", "dockShare", "0.5")])):
        for action in actions:
            session.call(*action)
        session.settle()
        session.persisted()
        session.restart()
        state = session.wait(lambda s: s["editor"].startswith("## Gamma"), f"restored {expected} dock")
        assert state["dock"]["kind"] == "assistant" and not state["dock"]["terminals"], state["dock"]
        assert state["diagnostics"]["kind"] == "log", state["diagnostics"]
        if expected == "folded":
            assert not state["dock"]["open"] and state["dock"]["height"] == state["dock"]["header"], state["dock"]
            assert state["layout"]["preview"] >= 120 and state["layout"]["resources"] > 60, state["layout"]
            shot("8-folded")
        elif expected == "maximized":
            assert state["dock"]["maximized"] and not state["layout"]["resources"], (state["dock"], state["layout"])
            assert state["layout"]["editor"], state["layout"]
        elif expected == "sides":
            widths = json.loads(session.call("widths"))
            assert not widths["tree"] and not widths["tools"], widths
            assert state["layout"]["overview"] == widths["window"] - 8, (state["layout"], widths)
        else:
            layout = state["layout"]
            assert abs(layout["resources"] - state["dock"]["height"]) <= 12, (layout, state["dock"])
            shot("16-restored-shared")
    assert session.first.read_text() == original


def fits(layout):
    """The slide frame keeps its ratio and touches the area on one side."""
    width, height = layout["frameWidth"], layout["frameHeight"]
    assert abs(width / height - layout["ratio"]) < 0.02, layout
    assert layout["areaWidth"] - width <= 2 or layout["areaHeight"] - height <= 2, layout


def bar(session, click):
    """The bar under the slide: render state, place in the presentation, playback."""
    status = lambda: json.loads(session.call("status"))

    def shown(number, editor, what):
        session.wait(lambda s: status()["number"] == number and s["editor"].startswith(editor), what, 15)

    session.call("select", "Welcome", "single")
    shown("1 / 5", "## Welcome", "first slide")
    assert status()["render"] == "Up to date", status()
    click("Previous slide")
    session.quiet(0.3)
    shown("1 / 5", "## Welcome", "nothing before the first slide")
    click("Next slide")
    shown("2 / 5", "## Alpha", "next slide, into a block")
    click("Next slide")
    shown("3 / 5", "## Beta", "next slide")
    # The states of a slide come before its neighbour, and are entered from their end going back.
    session.call("fakeStates", "3")
    click("Next slide")
    shown("4 / 7", "## Beta", "second state")
    assert status()["step"] == 1, status()
    click("Next slide")
    click("Next slide")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "past the last state", 15)
    click("Previous slide")
    session.wait(lambda s: s["editor"].startswith("## Beta") and status()["step"] == 2,
                 "back into the last state", 15)
    session.call("set", "diagnosticsKind", json.dumps("errors"))
    click("renderState")
    session.wait(lambda s: s["diagnostics"]["visible"] and s["diagnostics"]["kind"] == "log",
                 "render log from the state", 15)
    click("Close diagnostics")
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "selection")


def pointer(session, shot):
    """The same layout, driven with the mouse."""
    def click(label):
        assert session.call("click", label).strip() == "true", label

    def when(condition, what):
        return session.wait(condition, what, 15)

    widths = lambda: json.loads(session.call("widths"))
    before = widths()
    # Structure, work and tools start at 20, 52 and 28 % of the window.
    for name, share in (("tree", 0.2), ("work", 0.52), ("tools", 0.28)):
        assert abs(before[name] / before["window"] - share) <= 0.03, before
    layout = session.state()["layout"]
    fits(layout)
    assert 0 <= layout["controlsTop"] - layout["slideBottom"] <= 8, layout
    assert layout["previewAt"][1] < layout["editorAt"][1], layout
    assert layout["resourcesAt"][1] < layout["dockAt"][1], layout
    assert layout["editorAt"][0] < layout["resourcesAt"][0], layout
    bar(session, click)
    # The column splitters, then those inside the two columns.
    session.call("dragSplitter", "structureSplitter", "60", "0")
    session.settle()
    assert abs(widths()["tree"] - before["tree"] - 60) <= 6, (before, widths())
    state = session.state()
    session.call("dragSplitter", "toolsColumnSplitter", "0", "-80")
    session.settle()
    moved = session.state()
    assert abs(moved["dock"]["height"] - state["dock"]["height"] - 80) <= 8, (state["dock"], moved["dock"])
    before = widths()
    session.call("dragSplitter", "toolsSplitter", "-60", "0")
    session.settle()
    assert abs(widths()["tools"] - before["tools"] - 60) <= 6, (before, widths())
    assert abs(widths()["tree"] - before["tree"]) <= 1, (before, widths())
    state = session.state()
    session.call("dragSplitter", "workSplitter", "0", "50")
    session.settle()
    moved = session.state()["layout"]
    assert moved["preview"] - state["layout"]["preview"] >= 40, moved
    fits(moved)

    # The divider of Resources, then its tree and its viewer.
    look = lambda: json.loads(session.call("resources"))

    def seen(condition, what):
        end = time.monotonic() + 15
        while not condition(look()):
            assert time.monotonic() < end, (what, look())
            time.sleep(POLL)
        return look()

    before = look()
    session.call("dragSplitter", "resourceDivider", "0", "30")
    moved = seen(lambda r: abs(r["treeHeight"] - before["treeHeight"] - 30) <= 6
                 and r["split"] > before["split"], "divider")
    assert moved["width"] == moved["tree"] and moved["viewerTop"] > moved["treeHeight"], moved
    click("pixel.png")
    seen(lambda r: r["shown"] and r["details"].startswith("64 × 36 · PNG · "), "image and its metadata")
    shot("11-resource")
    click("Deselect image")
    seen(lambda r: not r["shown"] and not r["current"] and not r["selected"], "image deselected")
    click("pixel.png")
    session.call("resourceKey", str(0x01000013))  # Up
    seen(lambda r: r["shown"] and r["details"].startswith("200 × 100 · SVG · "), "next image with the arrows")
    shot("12-drawing")
    click("data.csv")
    seen(lambda r: r["textual"] and r["details"].startswith("CSV · "), "text file")
    shot("13-text")

    # Dragging writes the markup, from the viewer as from the tree.
    original = session.first.read_text()
    click("pixel.png")
    for source, what in (("", "viewer"), ("drawing.svg", "tree")):
        session.call("dragToEditor", source)
        link = "content/image/" + (source or "pixel.png")
        session.wait(lambda s: f"![]({link}){{width=100%}}" in session.first.read_text(), f"drag from the {what}", 15)
        session.call("keyWith", ord("Z"), 0x04000000)
        session.wait(lambda s: session.first.read_text() == original, f"undo of the {what} drag")

    session.call("rightClick", "pixel.png")
    session.accepted("pick", "Insert in the editor")
    session.wait(lambda s: session.first.read_text().count("![](content/image/pixel.png)") == 2, "menu insert", 15)
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo of the menu insert")

    for name, expected in (("dot.gif", "1 × 1 · GIF · "), ("notes.pdf", "PDF · ")):
        click(name)
        seen(lambda r: r["shown"] and r["details"].startswith(expected), name)
    shot("14-pdf")

    # Renaming and trashing are the operations of Files.
    content = session.first.parent / "content"
    session.call("rightClick", "data.csv")
    session.accepted("pick", "Rename")
    session.accepted("accept_field", "table.csv")
    session.wait(lambda s: (content / "table.csv").is_file() and not (content / "data.csv").exists(), "rename", 15)
    session.accepted("rightClick", "table.csv")
    session.settle()
    session.accepted("pick", "Trash")
    session.wait(lambda s: not (content / "table.csv").exists(), "trash", 15)

    before = session.state()["layout"]
    click("Slide")
    session.settle()
    assert session.state()["layout"] == before
    session.accepted("rightClick", "workSplitter")
    assert session.call("pick", "Fold the editor").strip() == "false"
    session.call("key", 0x01000000)
    # Each pane takes its column for a while, then gives the same layout back.
    before = session.wait(lambda s: True, "layout")["layout"]
    for pane, hidden in (("editor", "preview"), ("preview", "editor"), ("dock", "resources")):
        session.call("maximizePane", pane)
        session.settle()
        layout = session.state()["layout"]
        assert not layout[hidden], (pane, layout)
        if pane == "preview":
            fits(layout)
        session.call("maximizePane", pane)
        session.settle()
        assert session.state()["layout"] == before, (pane, before, session.state()["layout"])

    # Dock header: fold, unfold by a tab, maximise. The diagnostics have their own tabs.
    click("Fold (Ctrl+`)")
    when(lambda s: not s["dock"]["open"], "folded by its button")
    click("Assistant 1")
    when(lambda s: s["dock"]["open"] and s["dock"]["kind"] == "assistant", "unfolded by a tab")
    session.accepted("rightClick", "qmdSource")
    assert session.call("pick", "Maximize editor").strip() == "false", "no context menu on the source"
    session.call("sourceMenu")
    session.accepted("pick", "Maximize editor")
    when(lambda s: not s["layout"]["preview"], "editor maximized from its context menu")
    session.call("sourceMenu")
    session.accepted("pick", "Restore split")
    when(lambda s: s["layout"]["preview"] > 60, "split restored from the editor menu")
    click("maximizeDock")
    when(lambda s: s["dock"]["maximized"], "maximised by its button")
    click("maximizeDock")
    when(lambda s: not s["dock"]["maximized"], "restored by its button")
    click("diagnosticsButton")
    click("Errors")
    when(lambda s: s["diagnostics"]["kind"] == "errors", "errors tab")
    click("Render log")
    when(lambda s: s["diagnostics"]["kind"] == "log", "log tab")
    click("Close diagnostics")

    # The + menu, then closing what it made.
    click("New session")
    session.accepted("pick", "New assistant")
    when(lambda s: s["dock"]["kind"] == "assistant" and s["dock"]["assistant"] == 2, "new assistant from the menu")
    click("New session")
    session.accepted("pick", "New terminal")
    when(lambda s: s["dock"]["kind"] == "terminal" and s["dock"]["terminals"] == 1, "new terminal from the menu")
    title = session.state()["dock"]["selected"]
    click("Rename " + title)
    session.accepted("accept_field", "build")
    when(lambda s: s["dock"]["selected"] == "build", "terminal renamed in its tab")
    title = "build"
    click("Close " + title)
    when(lambda s: s["dock"]["terminals"] == 0, "terminal closed by its button")
    click("Close Assistant 2")
    when(lambda s: s["dock"]["assistant"] == 1, "assistant closed by its button")


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def dock(session, shot):
    """Sessions survive tabs, folding and maximising."""
    # Two conversations, each with its own unsent text.
    session.call("compose", "kept in the first")
    session.call("newAssistant")
    state = session.wait(lambda s: s["dock"]["assistant"] == 3, "second assistant")
    assert state["dock"]["draft"] == "", state["dock"]
    session.call("compose", "second")

    # Two shells in the folder of the document.
    marker = session.directory / "shell-marker"
    session.call("newTerminal")
    first = session.wait(lambda s: s["dock"]["terminals"] == 1 and s["dock"]["pid"] > 0, "terminal", 20)["dock"]
    session.call("newTerminal")
    second = session.wait(lambda s: s["dock"]["terminals"] == 2 and s["dock"]["pid"] not in (0, first["pid"]),
                          "second terminal", 20)["dock"]
    session.call("showTerminal", "0")
    session.call("shellText", f"cd . && pwd > {marker}\n")
    session.wait(lambda s: marker.is_file() and marker.read_text().strip() == str(session.first.parent),
                 "shell folder", 20)
    shot("6-terminal")

    session.call("showAssistant", "1")
    session.call("toggleDock")
    state = session.wait(lambda s: not s["dock"]["open"], "folded")
    assert state["dock"]["height"] == state["dock"]["header"], state["dock"]
    assert state["layout"]["resources"] > 400, state["layout"]
    session.call("toggleDock")
    session.call("maximizeDock", "true")
    state = session.wait(lambda s: s["dock"]["maximized"], "maximised")
    assert not state["layout"]["resources"] and state["dock"]["height"] > 550, (state["dock"], state["layout"])
    session.call("showTerminal", "0")
    state = session.wait(lambda s: s["dock"]["pid"] == first["pid"], "same shell")
    assert alive(first["pid"]) and alive(second["pid"])
    marker.unlink()
    session.call("shellText", f"echo again > {marker}\n")
    session.wait(lambda s: marker.is_file(), "shell still answers", 20)
    session.call("maximizeDock", "false")

    for key, draft in (("1", "kept in the first"), ("3", "second")):
        session.call("showAssistant", key)
        session.wait(lambda s: s["dock"]["draft"] == draft, f"draft of assistant {key}")

    # The preview takes the room it is given.
    state = session.state()
    fits(state["layout"])
    session.call("maximizePane", "preview")
    taller = session.wait(lambda s: s["layout"]["preview"] > state["layout"]["preview"], "taller preview")
    fits(taller["layout"])
    assert taller["layout"]["above"] > 20, taller["layout"]
    assert abs(taller["layout"]["above"] - taller["layout"]["below"]) <= 2, taller["layout"]
    shot("17-centred")
    session.call("maximizePane", "preview")
    session.call("set", "toolsShare", "0.4")
    session.settle()
    fits(session.state()["layout"])

    # Columns as narrow as in a tiled window: the dock and the preview stay usable.
    for name, structure, tools_share in (("9-narrow", "0.3", "0.3"), ("10-narrowest", "0.5", "0.4")):
        session.call("set", "structureShare", structure)
        session.call("set", "toolsShare", tools_share)
        session.call("showAssistant", "1")
        session.settle()
        status = json.loads(session.call("status"))
        for (_, end), (start, _) in zip(status["parts"], status["parts"][1:]):
            assert start >= end - 0.5, status
        assert status["parts"][-1][1] <= status["width"] + 0.5, status
        shot(name)
    session.call("set", "structureShare", "0.2")
    session.call("set", "toolsShare", "0.28")

    # Closing a session leaves the others.
    session.call("closeAssistant", "3")
    session.call("closeTerminal", "1")
    session.wait(lambda s: s["dock"]["terminals"] == 1 and s["dock"]["assistant"] == 1
                 and s["dock"]["draft"] == "kept in the first", "closed sessions")
    assert alive(first["pid"])


def arrows_scenario(session):
    """The arrows browse the slides while the pointer is over the panel, and only then."""
    keyboard = lambda: session.call("hasKeyboard", "PreviewPane").strip() == "true"

    def on(title):
        session.wait(lambda s: s["editor"].startswith("## " + title), title, 15)

    session.first.write_text(session.first.read_text().replace(
        "third", 'third\n\n[first]{.fragment fragment-index="0"} [together]{.fragment fragment-index="0"}'
                 '\n\n[second]{.fragment fragment-index="1"}'))
    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    on("Alpha")
    session.call("hover", "slideFrame")
    assert keyboard()
    session.call("key", 0x01000012)     # Qt.Key_Left
    on("Welcome")
    session.call("key", 0x01000014)     # Qt.Key_Right
    on("Alpha")
    # ↑ and ↓ move in the structure from there.
    session.call("key", 0x01000015)     # Qt.Key_Down
    on("Beta")
    session.call("key", 0x01000013)     # Qt.Key_Up
    on("Alpha")
    session.call("hover", "notice")
    assert not keyboard(), "the keyboard stays on the slide once the pointer left"

    # On a slide of the structure, ← and → browse as over Slide.
    session.call("focusTree")
    session.call("key", 0x01000014)
    on("Beta")
    session.call("key", 0x01000012)
    on("Alpha")

    # Reveal fragment groups are steps between rendered pages, in either direction.
    def wheel(delta, count=1):
        session.call("previewWheel", 0, delta, count, 0)

    def fragment(index):
        def read():
            state = json.loads(session.call("previewState"))
            return state if state["fragment"] == index and state["capturedFragment"] == index else None
        shown = session.until(read, f"fragment {index} captured", 10)
        assert shown["fragments"] == 2, shown

    session.call("select", "Beta", "single")
    wheel(-40, 3)
    on("Gamma")
    fragment(0)
    wheel(-120)
    fragment(1)
    wheel(-120)
    fragment(2)
    wheel(-120)
    on("{.center}")
    wheel(120)
    on("Gamma")
    assert json.loads(session.call("previewState"))["fragment"] == -1
    wheel(120, 2)
    fragment(0)
    wheel(40, 3)
    on("Beta")


# Stands for the Teaching quiz filter: a question slide, then one slide per .answer block.
QUIZ_FILTER = """
function Pandoc(doc)
  local blocks, number, i = pandoc.Blocks({}), 0, 1
  while i <= #doc.blocks do
    local heading, div = doc.blocks[i], doc.blocks[i + 1]
    if heading.t == "Header" and div and div.t == "Div" and div.classes:includes("quiz") then
      number = number + 1
      local attr = pandoc.Attr("", {}, {["data-quiz-number"] = tostring(number)})
      local function slide(title, content)
        blocks:insert(pandoc.Header(2, title, attr))
        blocks:extend(content)
      end
      local question, answers = pandoc.Blocks({}), {}
      for _, block in ipairs(div.content) do
        if block.t == "Div" and block.classes:includes("answer") then
          table.insert(answers, block)
        else
          question:insert(block)
        end
      end
      slide(heading.content, question)
      for _, answer in ipairs(answers) do
        slide("Answer " .. number, answer.content)
      end
      i = i + 2
    else
      blocks:insert(heading)
      i = i + 1
    end
  end
  doc.blocks = blocks
  return doc
end
"""

QUIZ_DECK = """---
format: revealjs
filters: [quiz.lua]
---

## Before

text

## Which one?

::: {.quiz}

- a
- [b]{.correct .fragment}

::: {.answer}

first explanation

:::

::: {.answer}

second explanation

:::

:::

## After

end
"""


def quiz_scenario(session, shots=None):
    """A slide rendering to several ones: one unit that unfolds, and a preview following the caret."""
    course = session.course.parent / "Quizzes"
    course.mkdir()
    (course / "_quarto.yml").write_text("project:\n  type: default\n  output-dir: dist\n")
    (course / "quiz.lua").write_text(QUIZ_FILTER)
    lecture = course / "index.qmd"
    lecture.write_text(QUIZ_DECK)

    def parts():
        return json.loads(session.call("parts"))

    def shown(part, row, what):
        end = time.monotonic() + 20
        while True:
            now = parts()
            thumbs = [item["thumb"] for item in now["rows"]]
            ready = now["part"] == part and now["cursor"] == row and now["step"] == max(part, 0) \
                and now["image"] and (not thumbs or now["image"] == thumbs[max(part, 0)])
            if ready:
                return now
            assert time.monotonic() < end, (what, now, session.state()["editor"])
            time.sleep(POLL)

    def cursor(text, part, row):
        session.call("cursor", session.state()["editor"].index(text))
        return shown(part, row, "caret on " + text)

    def grab(name):
        if shots:
            session.grab(shots / f"{name}.png")

    def order():
        return [row[1] for row in session.state()["rows"] if row[0] == "slide"]

    def undone():
        session.call("undo", "false")
        session.wait(lambda s: lecture.read_text() == QUIZ_DECK and s["render"] == "ok", "undo")

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", course)
    session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 3, "render of the quiz")
    quiz = "Quiz · Which one?"
    assert order() == ["Before", quiz, "After"], order()
    assert not parts()["rows"], "a quiz starts folded"

    session.call("select", quiz, "single")
    session.wait(lambda s: s["editor"].startswith("## Which one?"), "the whole quiz in the editor")
    shown(-1, quiz, "the whole quiz shows its question")
    session.call("unfold", quiz)
    now = parts()
    assert [row["title"] for row in now["rows"]] == ["Question", "Answer 1", "Answer 2"], now
    end = time.monotonic() + 20
    while len({item["thumb"] for item in parts()["rows"] if item["thumb"]}) != 3:
        assert time.monotonic() < end, ("a thumbnail each", parts())
        time.sleep(POLL)

    # A child opens its slide, its source under the caret.
    session.call("select", "Answer 2", "single")
    now = shown(2, "Answer 2", "second answer")
    assert [row["selected"] for row in now["rows"]] == [False, False, True], now
    assert not now["whole"][0]["selected"] and session.state()["selection"] == [now_id(session)], now
    grab("quiz-answer")

    # The preview follows the caret, both ways.
    cursor("- a", 0, "Question")
    cursor("first explanation", 1, "Answer 1")
    cursor("second explanation", 2, "Answer 2")
    cursor("## Which", 0, "Question")

    # Typed in an answer, the text is saved and rendered, and the answer stays shown.
    cursor("first explanation", 1, "Answer 1")
    before = shown(1, "Answer 1", "before typing")["image"]
    session.call("type", "changed ")
    session.wait(lambda s: "changed first" in lecture.read_text() and s["render"] == "ok", "typing")
    end = time.monotonic() + 20
    while shown(1, "Answer 1", "after typing")["image"] == before:
        assert time.monotonic() < end, "the preview shows the new render"
        time.sleep(POLL)
    undone()

    # ↑ and ↓ go through the parts; the arrows of Slide move the highlight.
    session.call("select", "Question", "single")
    shown(0, "Question", "question")
    session.call("walk", "1")
    shown(1, "Answer 1", "down")
    session.call("walk", "1")
    shown(2, "Answer 2", "down again")
    session.call("walk", "1")
    session.wait(lambda s: s["editor"].startswith("## After"), "below the quiz")
    session.call("walk", "-1")
    shown(2, "Answer 2", "back up into the last part")
    session.call("select", "Question", "single")
    shown(0, "Question", "question")
    assert session.call("click", "Next slide").strip() == "true"
    shown(1, "Answer 1", "next slide")

    # Wheel routing uses the buttons' rendered order and keeps the editor on the quiz part.
    wheel = lambda delta, count=1: session.call("previewWheel", 0, delta, count, 0)
    session.call("select", "Before", "single")
    wheel(120)
    assert parts()["cursor"] == "Before", parts()
    wheel(-120)
    session.until(lambda: parts()["cursor"] == quiz and parts()["step"] == 0, "one page for one detent")
    def preview():
        return json.loads(session.call("previewState"))
    count = preview()["fragments"]
    assert count > 0, "the rendered question has a fragment"
    for index in range(count + 1):
        session.until(lambda: preview()["capturedFragment"] == index, f"question fragment {index}")
        assert parts()["cursor"] == quiz and parts()["step"] == 0, parts()
        if index < count:
            wheel(-120)
    wheel(-20, 6)
    shown(1, "Answer 1", "one page for one accumulated detent")
    session.call("previewWheel", 120, 0, 1, 0)
    session.call("previewWheel", 0, -120, 1, 0x04000000)
    assert parts()["step"] == 1, parts()

    session.call("previewTouch", 0, 0, "Begin")
    session.call("previewTouch", -24, -120, "Update")
    assert parts()["step"] == 1, parts()
    session.call("previewTouch", 0, -60, "Update")
    session.call("previewTouch", -96, 0, "Update")
    session.call("previewTouch", -96, 0, "Momentum")
    session.call("previewTouch", 0, 0, "End")
    shown(2, "Answer 2", "one page per touchpad gesture, including momentum")

    def overview_selection(title):
        rows = [row for view in overview(session)["views"] for row in view["rows"] if row["selected"]]
        assert [row["title"] for row in rows] == [title], rows

    session.call("set", "overview", "true")
    session.call("mode", "timeline")
    session.accepted("click", "Fit planned timeline")
    timeline_wheel = lambda delta: session.call("timelineWheel", 100, delta, 0)
    timeline_wheel(-120)
    session.wait(lambda s: s["editor"].startswith("## After"), "wheel after the quiz in Timeline")
    overview_selection("After")
    timeline_wheel(-120)
    overview_selection("After")
    timeline_wheel(120)
    assert parts()["step"] == 2, parts()
    overview_selection(quiz)
    timeline_wheel(120)
    timeline_wheel(120)
    assert parts()["step"] == 0, parts()
    timeline_wheel(120)
    session.until(lambda: preview()["capturedFragment"] == count - 1, "Timeline hides one fragment")
    overview_selection(quiz)
    timeline_wheel(-120)
    session.until(lambda: preview()["capturedFragment"] == count, "Timeline reveals one fragment")
    timeline_wheel(-360)
    session.wait(lambda s: s["editor"].startswith("## After"), "back to After in Timeline")
    session.call("mode", "sheet")
    wheel(120)
    assert parts()["step"] == 2, parts()
    overview_selection(quiz)
    session.call("set", "overview", "false")
    shown(2, "Answer 2", "the quiz page is retained when returning to Editor")

    # Fragment − and + stay within the slide shown.
    assert session.call("click", "Previous fragment").strip() == "true"
    session.call("select", "Question", "single")
    shown(0, "Question", "question again")
    for button in ("Previous fragment", "Next fragment", "Next fragment"):
        session.call("click", button)
        session.quiet(1)
        assert parts()["part"] == 0 and parts()["step"] == 0, (button, parts())

    # Whatever is done to a child is done to the whole quiz.
    session.call("select", "Answer 1", "single")
    shown(1, "Answer 1", "child")
    session.call("operate", "duplicate", "{}")
    session.wait(lambda s: order() == ["Before", quiz, quiz, "After"], "duplicate from a child")
    assert lecture.read_text().count("::: {.quiz}") == 2 and lecture.read_text().count("::: {.answer}") == 4
    undone()
    session.call("select", "Answer 2", "single")
    shown(2, "Answer 2", "child")
    session.call("operate", "delete", "{}")
    session.wait(lambda s: order() == ["Before", "After"], "delete from a child")
    assert "quiz}" not in lecture.read_text() and "explanation" not in lecture.read_text()
    undone()
    session.call("select", "Answer 1", "single")
    shown(1, "Answer 1", "child")
    session.call("shift", "-1")
    session.wait(lambda s: order() == [quiz, "Before", "After"] or order()[:2] == [quiz, "Before"], "move from a child")
    assert lecture.read_text().index("## Which") < lecture.read_text().index("## Before")
    undone()

    # A child is dragged as the quiz, and a drop on a child lands after the quiz.
    if not parts()["rows"]:
        session.call("unfold", quiz)
    session.call("dropOn", "Answer 2", "After", "0.8")
    session.wait(lambda s: order() == ["Before", "After", quiz], "drag of a child")
    undone()
    if not parts()["rows"]:
        session.call("unfold", quiz)
    session.call("dropOn", "After", "Question", "0.2")
    session.quiet(1)
    assert lecture.read_text() == QUIZ_DECK, "already after the quiz: nothing to move"
    session.call("dropOn", "Before", "Answer 1", "0.2")
    session.wait(lambda s: order() == [quiz, "Before", "After"], "drop on a child")
    assert lecture.read_text().index("second explanation") < lecture.read_text().index("## Before")
    undone()
    grab("quiz-tree")
    lost = [line for line in session.warnings() if "Cannot open" in line]
    assert not lost, lost


def now_id(session):
    return session.state()["primary"]


def hide_scenario(session):
    """Hide slide comments the whole slide out, the deck drops it, Show slide gives the source back."""
    commented = lambda: session.call("commented").strip() == "true"

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    source = session.first.read_text()
    assert not commented()
    session.call("operate", "hide", "{}")
    session.wait(lambda s: s["editor"].startswith("<!--\n## Alpha") and s["render"] == "ok", "hidden slide", 30)
    assert commented() and "<!--\n## Alpha\n\nfirst text\n-->\n" in session.first.read_text()
    session.call("select", "Welcome", "single")
    session.call("previewWheel", 0, -120, 1, 0)
    session.wait(lambda s: s["editor"].startswith("## Beta"), "wheel skips the hidden slide")
    session.call("previewWheel", 0, 120, 1, 0)
    session.wait(lambda s: s["editor"].startswith("## Welcome"), "wheel skips the hidden slide backwards")
    session.call("select", "Alpha", "single")
    session.call("operate", "hide", "{}")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n" and s["render"] == "ok", "shown slide", 30)
    assert not commented() and session.first.read_text() == source


def titles_scenario(session, shots=None):
    """A slide is named from the source menu or in the structure, by the same comment."""
    bare = "## Alpha\n\nfirst text\n"
    escape, enter, f2 = 0x01000000, 0x01000004, 0x01000031

    def field(name):
        return json.loads(session.call("nameState", name))

    def titled(title):
        session.wait(lambda s: s["editor"].startswith(f"## Alpha\n<!-- title: {title} -->\n")
                     and s["render"] == "ok", title, 30)
        assert session.call("rowTitle").strip() == title, session.call("rowTitle")

    def typed(text):
        for character in text:
            session.call("key", ord(character.upper()))

    def grab(name):
        if shots:
            session.grab(shots / f"{name}.png")

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("click", "Alpha")
    session.wait(lambda s: s["editor"] == bare, "slide source")
    source = session.first.read_text()
    assert not field("rowName")["visible"]

    session.call("sourceMenu")
    session.accepted("pick", "Rename")
    session.accepted("accept_field", "one")
    titled("one")
    session.call("sourceMenu")
    session.accepted("pick", "Rename")
    session.accepted("accept_field", "")
    session.wait(lambda s: s["editor"] == bare, "rename cleared from the source menu")
    assert session.call("keyboardIn", "EditorPane").strip() == "true"
    session.call("sourceMenu")
    session.accepted("pick", "Rename")
    session.accepted("accept_field", "one")
    titled("one")

    # In the structure: F2 puts the field on the row; leaving it renames.
    session.call("click", "Gamma")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "another slide")
    session.call("click", "one")
    titled("one")
    session.quiet(0.6)     # not a double click
    session.call("key", f2)
    session.until(lambda: field("rowName")["editing"], "rowName", 5, lambda: field("rowName"))
    typed("two")
    grab("titles-row")
    session.call("click", "Gamma")
    session.wait(lambda s: "<!-- title: two -->" in session.first.read_text(), "renamed on leaving", 15)
    session.wait(lambda s: s["editor"].startswith("## Gamma") and session.call("rowTitle").strip() == "Gamma",
                 "the other slide stays selected", 15)

    # The menu, and an empty name.
    session.call("click", "two")
    titled("two")
    session.quiet(0.6)
    session.call("click", "two")     # the name of the row already selected
    session.until(lambda: field("rowName")["editing"], "rowName", 5, lambda: field("rowName"))
    session.call("key", escape)
    session.until(lambda: not field("rowName")["visible"], "rowName closed", 5, lambda: field("rowName"))
    session.call("rightClick", "two")
    session.accepted("pick", "Rename")
    session.accepted("accept_field", "")
    session.wait(lambda s: s["editor"] == bare, "title removed", 15)
    assert session.first.read_text() == source and session.call("rowTitle").strip() == "Alpha"


def room_scenario(session, shots=None):
    """Three blank lines to write in after each slide, in the file only once written in."""
    def state():
        return json.loads(session.call("editorState"))

    def written(expected, what):
        session.wait(lambda s: session.first.read_text() == expected and not s["dirty"] and not s["inFlight"], what)

    def grab(name):
        if shots:
            session.grab(shots / f"{name}.png")

    bare = "## Alpha\n\nfirst text"
    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == bare + "\n", "slide source")
    source = session.first.read_text()
    now = state()
    assert now["raw"] == bare + "\n\n\n" and now["text"] == bare, now
    session.quiet(1)
    assert not session.state()["dirty"] and session.first.read_text() == source
    grab("room-slide")

    # The last of the three lines: it is written with the two above, the file's own gap stays.
    session.call("focusEditor")
    session.call("cursor", len(bare) + 3)
    session.call("key", ord("Z"))
    written(source.replace("first text\n", "first text\n\n\nz\n"), "written in the room")
    assert state()["raw"] == bare + "\n\n\nz\n\n\n" and state()["cursor"] == len(bare) + 4, state()
    session.call("key", 0x01000003)     # Backspace
    written(source, "emptied again")

    # Several slides: each has its room, and what is added stays apart from the next one.
    session.accepted("click", "Edit entire presentation")
    session.wait(lambda s: s["editor"] == source and s["selection"] == ["doc"], "document source")
    assert session.first.read_text() == source
    now = state()
    assert now["raw"].count("first text\n\n\n\n## Beta") == 1 and now["text"] == source[:-1], now
    grab("room-document")
    session.call("focusEditor")
    at = now["raw"].index("first text") + len("first text\n")
    session.call("cursor", at)
    session.call("key", ord("Y"))
    written(source.replace("first text\n", "first text\ny\n"), "written under the slide")
    session.call("replaceAll", "y", "x")
    written(source.replace("first text\n", "first text\nx\n"), "replaced")


def selection_scenario(session):
    """Alt+Shift+arrows grow and shrink the selection, past the lines shown; then act on it."""
    def state():
        return json.loads(session.call("editorState"))

    def selected():
        return state()["selected"]

    def press(key, expected, modifiers=ALT | SHIFT):
        session.call("keyWith", key, modifiers)
        end = time.monotonic() + 10
        while selected() != expected:
            assert time.monotonic() < end, (selected(), expected, state())
            time.sleep(POLL)

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    slide = "## Alpha\n\nfirst **bold text** here"
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    session.call("focusEditor")
    session.call("edit", 0, 1000, json.dumps("## Alpha\n\nfirst **bold text** here"))
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "saved")
    session.quiet(0.5)                  # the tokens of the new text
    session.call("cursor", slide.index("text"))
    levels = ["text", "bold text", "**bold text**", "first **bold text** here", slide]
    for level in levels:
        press(RIGHT, level)
    for level in reversed(levels[:-1]):
        press(LEFT, level)
    press(LEFT, "")
    assert state()["cursor"] == slide.index("text"), state()

    # The assistant is given the selected text; its answer goes back inside the line.
    session.call("cursor", slide.index("text"))
    for level in levels[:3]:
        press(RIGHT, level)
    session.call("askSelection")
    session.quiet(1)
    answer = json.loads(session.call("answerSelection", "_brave_"))
    assert answer["proposal"]["base"] == "first **bold text** here\n", answer
    assert answer["proposal"]["text"] == "first _brave_ here\n", answer
    session.call("focusEditor")

    # Past the slide: the block is wider than what is shown, and typing just done is kept.
    session.call("select", "Alpha", "single")
    session.call("operate", "group", json.dumps({"value": "Part"}))
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC -->\n<!-- title: Part"), "grouped")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "slide in the block")
    session.call("focusEditor")
    session.call("edit", 0, 1000, json.dumps(slide + " typed"))
    for level in ["typed", "first **bold text** here typed", slide + " typed"]:
        press(RIGHT, level)
    session.call("keyWith", RIGHT, ALT | SHIFT)
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC -->\n<!-- title: Part"), "block shown")
    block = state()["text"].rstrip("\n")
    assert selected() == block and slide + " typed" in session.first.read_text(), (selected(), block)
    assert state()["block"] and state()["start"] == state()["end"], state()
    press(LEFT, slide + " typed")

    # Ctrl+D on a slide duplicates it through the structure, Delete removes a selected slide.
    session.call("keyWith", ord("D"), CONTROL)
    session.wait(lambda s: session.first.read_text().count("here typed") == 2, "duplicated slide")
    session.wait(lambda s: s["editor"].startswith("## Alpha") and not s["inFlight"], "copy shown")
    session.call("focusEditor")
    session.call("cursor", slide.index("here"))
    for level in ["here", "first **bold text** here typed", slide + " typed"]:
        press(RIGHT, level)
    session.call("key", DELETE)
    session.wait(lambda s: session.first.read_text().count("here typed") == 1, "deleted slide")


def margin_scenario(session, shots=None):
    """The margin highlights brackets on hover, selects them on click, and opens their menu."""
    def state():
        return json.loads(session.call("editorState"))

    def selected():
        return state()["selected"]

    def guides():
        return {item["label"]: item for item in reversed(json.loads(session.call("structures")))}

    def point(x, y, button=0):
        return json.loads(session.call("point", x, y, button))

    source = ("## Alpha\n\nfirst paragraph\nwith two lines\n\n:::: {.columns}\n::: {.column width=\"50%\"}\n"
              "::: {.fragment}\ninside\n:::\n:::\n::::\n\n```python\nx = 1\n```")
    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    # The structures pointed at must be in view: the editor takes its whole column.
    session.call("maximizePane", "editor")
    session.call("focusEditor")
    session.call("edit", 0, 1000, json.dumps(source))
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "saved")
    session.wait(lambda s: "fragment" in guides() and "code · python" in guides(), "guides")
    found = guides()
    assert "slide" not in found, "the slide shown as a whole has no bracket"
    assert [found[name]["lane"] for name in ("columns", "column", "fragment")] == [0, 1, 2], found
    line = found["fragment"]["height"] / 3

    # Hovering identifies the guide without showing a label.
    fragment = found["fragment"]
    hover = point(fragment["x"], fragment["y"])
    assert hover["hovered"] == "fragment" and not hover["label"], hover
    if shots:
        session.grab(shots / "margin-hover.png")
    paragraph = found["paragraph"] if found["paragraph"]["top"] < found["columns"]["top"] else None
    assert paragraph, found
    assert point(fragment["x"], found["columns"]["top"] - 2 * line - 2)["hovered"] == "paragraph"

    # A click selects all of it, delimiters included, without scrolling; Shrink comes back.
    cursor = state()["cursor"]
    before = point(found["column"]["x"], found["column"]["y"])["contentY"]
    after = point(found["column"]["x"], found["column"]["y"], LEFT_BUTTON)["contentY"]
    assert selected() == '::: {.column width="50%"}\n::: {.fragment}\ninside\n:::\n:::', selected()
    assert before == after and state()["text"] == source
    # Its lines are painted: no text is selected and the cursor has not moved.
    now = state()
    assert now["block"] and now["start"] == now["end"] == cursor, now
    if shots:
        session.grab(shots / "margin-block.png")
    session.call("keyWith", LEFT, ALT | SHIFT)
    assert selected() == "" and not state()["block"] and state()["cursor"] == cursor, state()

    # A second click on a selected structure leaves it.
    point(found["column"]["x"], found["column"]["y"], LEFT_BUTTON)
    assert state()["block"], state()
    point(found["column"]["x"], found["column"]["y"], LEFT_BUTTON)
    assert not state()["block"] and state()["cursor"] == cursor and state()["text"] == source, state()

    # Ctrl+C keeps it, Escape leaves it, typing goes to the cursor, Ctrl+X takes it away.
    point(found["fragment"]["x"], found["fragment"]["y"], LEFT_BUTTON)
    session.call("keyWith", ord("C"), CONTROL)
    assert state()["block"] and state()["cursor"] == cursor, state()
    session.call("key", ESCAPE)
    assert not state()["block"] and state()["text"] == source, state()
    point(found["fragment"]["x"], found["fragment"]["y"], LEFT_BUTTON)
    session.call("type", "!")
    assert state()["text"] == source[:cursor] + "!" + source[cursor:] and not state()["block"], state()
    session.call("key", BACKSPACE)
    assert state()["text"] == source, state()
    session.stable(lambda: session.call("structures"))
    point(guides()["fragment"]["x"], guides()["fragment"]["y"], LEFT_BUTTON)
    session.call("clickCursor")
    assert not state()["block"] and state()["cursor"] == cursor and state()["text"] == source, state()
    point(guides()["fragment"]["x"], guides()["fragment"]["y"], LEFT_BUTTON)
    session.call("keyWith", ord("X"), CONTROL)
    assert "{.fragment}" not in state()["text"], state()
    session.call("cursor", len(state()["text"]))
    session.call("keyWith", ord("V"), CONTROL)
    assert state()["text"].endswith("::: {.fragment}\ninside\n:::"), state()
    session.call("edit", 0, 1000, json.dumps(source))
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "restored")
    session.stable(lambda: session.call("structures"))

    # Right click: the structure is selected and the menu offers the existing actions.
    point(found["columns"]["x"], found["columns"]["y"], RIGHT_BUTTON)
    assert selected().startswith(":::: {.columns}") and selected().endswith("::::"), selected()
    if shots:
        session.grab(shots / "margin-menu.png")
    session.call("key", DOWN)
    session.call("key", DOWN)           # Duplicate
    session.call("key", RETURN)
    session.wait(lambda s: s["editor"].count("{.columns}") == 2, "duplicated from the menu")
    session.stable(lambda: session.call("structures"))

    # The last entry of the menu hands the selection to the assistant.
    session.call("focusEditor")
    code = guides()["code · python"]
    point(code["x"], code["y"], RIGHT_BUTTON)
    for _ in range(4):
        session.call("key", DOWN)
    session.call("key", RETURN)
    session.until(lambda: session.call("assistantScope").strip() == "assistant selection", "scope", 10)
    assert session.call("assistantScope").strip() == "assistant selection", session.call("assistantScope")
    assert selected() == "```python\nx = 1\n```", selected()

    # With the block shown, its slide gets the bracket and the block none; the structure removes it.
    session.call("focusEditor")
    session.call("select", "Alpha", "single")
    session.call("operate", "group", json.dumps({"value": "Part"}))
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC -->\n<!-- title: Part"), "block shown")
    session.wait(lambda s: "slide" in guides(), "bracket of the slide")
    assert "block · Part" not in guides(), guides()
    session.stable(lambda: session.call("structures"))
    slide = guides()["slide"]
    point(slide["x"], slide["y"], LEFT_BUTTON)
    assert selected().startswith("## Alpha"), selected()
    session.call("key", DELETE)
    session.wait(lambda s: "{.columns}" not in session.first.read_text(), "slide deleted")


TAB, BACKTAB, ESCAPE, RETURN, SHIFT = 0x01000001, 0x01000002, 0x01000000, 0x01000004, 0x02000000
HEAD = "## Alpha\n\n"
LEFT, RIGHT, DELETE, CONTROL, ALT = 0x01000012, 0x01000014, 0x01000007, 0x04000000, 0x08000000
DOWN, LEFT_BUTTON, RIGHT_BUTTON = 0x01000015, 1, 2
BACKSPACE = 0x01000003
UP, KEY_D, KEY_X, KEY_Z = 0x01000013, 0x44, 0x58, 0x5a


def snippets_scenario(session):
    """Every snippet of the file, typed and expanded with real Tab keys, then its fields and undo."""
    definitions = json.loads((CONFIG / "src/workbench/editor/snippets.json").read_text())
    by_prefix = {item["prefix"]: item["body"] for item in definitions.values()}

    def state():
        return json.loads(session.call("editorState"))

    def buffer(text):
        """Replace the buffer by `text`, the cursor at its end, once the previous one is saved."""
        session.wait(lambda s: not s["inFlight"], "saved")
        session.call("edit", 0, 1000, json.dumps(text))
        assert state()["raw"].startswith(text) and not state()["raw"][len(text):].strip(), state()

    def key(code, modifiers=None):
        if modifiers is None:
            session.call("key", code)
        else:
            session.call("keyWith", code, modifiers)

    def typed(text):
        session.call("type", text)

    def check(text, selection=None, cursor=None, what=""):
        now = state()
        # The buffer may go on with the room kept to write in.
        assert now["raw"].startswith(text) and not now["raw"][len(text):].strip(), (what, now["raw"], text)
        if selection is not None:
            assert now["text"][now["start"]:now["end"]] == selection, (what, now)
        if cursor is not None:
            assert now["cursor"] == cursor, (what, now, cursor)

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    session.call("focusEditor")
    assert state()["loaded"] == len(definitions) == 27, state()

    actions = ["Empty div", "Fragment", "Code block", "Speaker notes", "",
               "Columns 50/50", "Columns 30/70", "Columns 70/30", "Three equal columns"]
    structures = [
        ("::: {{}}\n{}\n:::", "  alpha\n  beta"),
        ("::: {{.fragment}}\n{}\n:::", "  alpha\n  beta"),
        ("```{{python}}\n{}\n```", "  x = '$1'\n  print(x)"),
        ("::: {{.notes}}\n{}\n:::", "  alpha\n  beta"),
        (':::: {{.columns}}\n::: {{.column width="50%"}}\n{}\n:::\n\n'
         '::: {{.column width="50%"}}\n\x01\n:::\n::::', "  alpha\n  beta"),
        (':::: {{.columns}}\n::: {{.column width="30%"}}\n{}\n:::\n\n'
         '::: {{.column width="70%"}}\n\x01\n:::\n::::', "  alpha\n  beta"),
        (':::: {{.columns}}\n::: {{.column width="70%"}}\n{}\n:::\n\n'
         '::: {{.column width="30%"}}\n\x01\n:::\n::::', "  alpha\n  beta"),
        (':::: {{.columns}}\n::: {{.column width="33.33%"}}\n{}\n:::\n\n'
         '::: {{.column width="33.33%"}}\n\x01\n:::\n\n'
         '::: {{.column width="33.33%"}}\n\x01\n:::\n::::', "  alpha\n  beta"),
    ]
    for action, (template, content) in zip(filter(None, actions), structures):
        for selected in ("", content):
            base = HEAD + (selected or "  ") + "\n\nNext paragraph."
            buffer(base)
            session.call("selectRange", len(HEAD) if selected else len(HEAD) + 2,
                         len(HEAD) + len(selected) if selected else len(HEAD) + 2)
            assert json.loads(session.call("qmdStructureMenu")) == actions, action
            session.call("pickQmdStructure", actions.index(action))
            lines = template.format("\x00").splitlines()
            before, after = "\n".join("  " + line if line else "" for line in lines).replace("\x01", "").split("\x00")
            body = selected.removeprefix("  ")
            expected = HEAD + before + body + after + "\n\nNext paragraph."
            session.wait(lambda s: s["editor"] == expected + "\n" and not s["inFlight"], action)
            check(expected, cursor=len(HEAD + before + body), what=action)
            session.call("undo", "false")
            session.wait(lambda s: s["editor"] == base + "\n", f"undo {action}")
            session.call("undo", "true")
            session.wait(lambda s: s["editor"] == expected + "\n", f"redo {action}")

    # Wrap existing delimiters, with the final selected line break outside the wrapper.
    for action, content, opening, closing in (
        ("Code block", "```text\nsource\n```", "````{python}", "````"),
        ("Fragment", ":::: {.columns}\n::: {.column width=\"50%\"}\nsource\n:::\n::::",
         "::::: {.fragment}", ":::::"),
    ):
        base = HEAD + content + "\n\nNext paragraph."
        buffer(base)
        session.call("selectRange", len(HEAD), len(HEAD + content) + 1)
        assert json.loads(session.call("qmdStructureMenu")) == actions
        session.call("pickQmdStructure", actions.index(action))
        expected = HEAD + opening + "\n" + content + "\n" + closing + "\n\nNext paragraph."
        session.wait(lambda s: s["editor"] == expected + "\n" and not s["inFlight"], "nested delimiters")
        assert expected in session.first.read_text()

    # Every prefix, indented: the text, the first field, then Tab to the end of the snippet.
    for prefix, body in by_prefix.items():
        lines = [body[0]] + ["  " + line if line else "" for line in body[1:]]
        source = "\n".join(lines)
        defaults = dict(re.findall(r"\$\{(\d+):([^}]*)\}", source))
        fields, text, done = {}, "", 0
        for match in re.finditer(r"\$\{(\d+)(?::[^}]*)?\}", source):
            text += source[done:match.start()]
            done = match.end()
            number = int(match[1])
            fields.setdefault(number, []).append(len(text))
            text += defaults.get(match[1], "")
        text += source[done:]
        order = sorted(number for number in fields if number) + [0]
        fields.setdefault(0, [len(text)])
        base = HEAD + "  "
        buffer(base + prefix)
        key(TAB)
        for place, number in enumerate(order):
            check(base + text, defaults.get(str(number), ""), None, f"{prefix} field {number}")
            start = len(base) + fields[number][0]
            assert state()["start"] == start, (prefix, number, state(), start)
            if place + 1 < len(order):
                key(TAB)
        assert not state()["session"], (prefix, state())

    # Literal expectations, so that the check above is not only the same reading of the file twice.
    buffer(HEAD + "frag")
    key(TAB)
    check(HEAD + "::: {.fragment}\n\n:::", cursor=len(HEAD) + 16)
    buffer(HEAD + "a ->")
    key(TAB)
    check(HEAD + "a {{< arrow >}}")

    # One undo step removes the expansion and keeps what was typed; redo puts it back.
    buffer(HEAD + "frag")
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "trigger saved")
    key(TAB)
    session.wait(lambda s: "::: {.fragment}" in session.first.read_text() and not s["inFlight"], "expansion saved")
    session.call("undo", "false")
    session.wait(lambda s: s["editor"] == HEAD + "frag\n", "undo of the expansion")
    assert "::: {.fragment}" not in session.first.read_text()
    session.call("undo", "true")
    session.wait(lambda s: s["editor"] == HEAD + "::: {.fragment}\n\n:::\n", "redo of the expansion")
    session.call("focusEditor")
    # Not yet saved when Tab comes: still two steps.
    buffer(HEAD + "fit")
    key(TAB)
    session.wait(lambda s: "r-fit-text" in session.first.read_text() and not s["inFlight"], "expansion saved")
    session.call("undo", "false")
    session.wait(lambda s: s["editor"] == HEAD + "fit\n", "undo right after typing")
    session.call("focusEditor")

    # Columns: values replace the defaults, a body takes several lines and a snippet of its own,
    # then Tab goes on with the outer fields.
    buffer(HEAD + "cols")
    key(TAB)
    typed("30%")
    key(TAB)
    typed("- a")
    key(RETURN)
    typed("b")
    key(RETURN)
    key(RETURN)                         # leaves the list
    typed("frag")
    key(TAB)
    typed("inside")
    key(TAB)                            # end of the inner snippet: the outer width
    assert state()["text"][state()["start"]:state()["end"]] == "50%", state()
    key(BACKTAB, SHIFT)
    key(TAB)
    typed("70%")
    key(TAB)
    typed("right")
    key(TAB)
    check(HEAD + ':::: {.columns}\n::: {.column width="30%"}\n- a\n- b\n\n::: {.fragment}\ninside\n:::\n:::\n\n'
          '::: {.column width="70%"}\nright\n:::\n::::', what="columns")
    assert state()["cursor"] == len(state()["text"]) and not state()["session"], state()

    # One field written twice, filled by real key presses.
    buffer(HEAD + "BLOC")
    key(TAB)
    key(0x37)                           # "7", over the selected default
    key(0x32)
    mirrored = HEAD + '<!-- BLOC -->\n\n## BLOC 72 {.bloc data-name="Bloc 72"}\n<!-- title:  -->\n\n'
    session.wait(lambda s: state()["raw"].startswith(mirrored), "mirrored field")
    key(TAB)                            # the editorial title
    assert state()["start"] == mirrored.index("title: ") + 7, state()
    key(TAB)
    check(mirrored, cursor=len(mirrored))

    # Escape, or moving away, ends the filling: Tab indents again.
    buffer(HEAD + "cols")
    key(TAB)
    key(ESCAPE)
    assert not state()["session"], state()
    buffer(HEAD + "gap")
    key(TAB)
    assert state()["session"]
    key(0x01000013)                     # Qt.Key_Up: out of the field
    session.until(lambda: not state()["session"], "out of the field", 5, state)

    # Tab keeps its usual job after a longer word or a symbol that is part of something.
    for text in ("maps", "width=", "a-", "nothing "):
        buffer(HEAD + text)
        key(TAB)
        check(HEAD + text + "  ", what=text)

    # A completion list comes first; inside braces already closed it offers classes, not a new div.
    buffer(HEAD)
    session.call("complete", "{{< vi")
    assert state()["completions"] == ["video"], state()
    key(TAB)
    check(HEAD + "{{< video >}}")
    buffer(HEAD + "bloc")
    key(TAB)
    session.call("complete", "frag")          # over the selected "content"
    assert state()["completions"] == ["fragment"], state()
    key(TAB)
    check(HEAD + "::: {.fragment}\n\n:::", what="class inside the braces of a snippet")
    key(TAB)                            # then on to the body
    check(HEAD + "::: {.fragment}\n\n:::", cursor=len(HEAD) + 16)


def colours(session, line):
    return {colour for _, _, colour in json.loads(session.call("painted", line))}


def painted(session, line, colour, what):
    end = time.monotonic() + 15
    while time.monotonic() < end:
        if colour in colours(session, line):
            return
        time.sleep(POLL)
    raise AssertionError(f"{what}: {session.call('painted', line)}\n{session.state()['editor']!r}")


def syntax_scenario(session):
    """Colours in the real editor; needs the published highlighter."""
    title, marker, comment = "#dce1de", "#d9a441", "#7fb069"

    def edit(first, count, text):
        session.call("edit", first, count, json.dumps(text))

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    painted(session, 0, title, "heading")

    # A parse error above the heading: it keeps its colour, moved with its line.
    edit(0, 0, "a **b\n\n")
    session.quiet(0.5)
    assert title in colours(session, 2), session.call("painted", 2)
    # Local marks are painted where nothing was analysed.
    edit(4, 1, "<!-- BLOC: X -->\n:::\n<!-- typing\nstill")
    painted(session, 4, marker, "block marker")
    assert not colours(session, 5), session.call("painted", 5)        # ":::", as in Zed
    painted(session, 6, comment, "comment being typed")
    painted(session, 7, comment, "its next line")
    edit(4, 4, "first text")

    # Removing the lines again, then a line inserted before a correct document.
    edit(0, 2, "")
    painted(session, 0, title, "heading after deletion")
    assert not colours(session, 2), session.call("painted", 2)
    edit(0, 0, "- item\n\n")
    painted(session, 0, "#c5c8c6", "inserted list")
    painted(session, 2, title, "heading after insertion")
    edit(0, 2, "")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n" and not s["dirty"], "restored")

    # Colouring many lines reports the text once, not once per line: the editor went through the
    # whole document each time, and a long one froze the window.
    before = int(session.stable(lambda: session.call("textSignals")))
    edit(2, 1, "\n".join(f"**line {number}**" for number in range(40)))
    painted(session, 41, "#96cbfe", "forty lines coloured")
    session.quiet(1)
    told = int(session.call("textSignals")) - before
    assert told <= 8, f"the text was reported {told} times"


def picker_scenario(session):
    """The explorer of the bar, in its own process, beside the folder picker of the Workbench."""
    def picker():
        return json.loads(session.call("picker"))

    def explorer(function, *arguments):
        result = subprocess.run(["qs", "-p", path, "ipc", "call", "explorer", function, *arguments],
                                env=session.env, capture_output=True, text=True, timeout=10)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout

    def until(read, condition, what):
        end = time.monotonic() + 20
        value = None
        while time.monotonic() < end:
            try:
                value = read()
                if condition(value):
                    return value
            except (RuntimeError, ValueError, TypeError, KeyError, subprocess.TimeoutExpired):
                pass
            time.sleep(POLL)
        raise AssertionError(f"timeout: {what}\n{value}")

    def main_state():
        return json.loads(explorer("state"))

    def stored():
        return json.loads(preferences.read_text())

    course = session.course
    other = session.directory / "other"
    for index in range(60):
        (other / f"folder{index:02}").mkdir(parents=True)
    preferences = session.directory / "xdg/state/quarto-workbench/quickshell/files.json"
    preferences.parent.mkdir(parents=True, exist_ok=True)

    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["doc"], "course open")

    # The explorer starts after the Workbench: what it stores is read when a picker opens.
    path = str(session.directory / "config/explorer.qml")
    shutil.copy(Path(__file__).with_name("explorer.qml"), path)
    preferences.write_text(json.dumps({"favorites": [str(other)]}))
    log = (session.directory / "explorer.log").open("w")
    process = subprocess.Popen(["qs", "-p", path], env=session.env, stdout=log, stderr=log)
    try:
        until(main_state, lambda s: s["location"], "explorer started")
        explorer("go", str(other))
        until(main_state, lambda s: s["location"] == str(other) and len(s["names"]) == 60, "explorer")
        explorer("work", "folder", "5", "400")
        before = until(main_state, lambda s: s["contentY"] == 400, "explorer scrolled")
        saved = preferences.read_bytes()

        session.call("pickFolder")
        state = until(picker, lambda s: s["directory"] == str(course), "picker in the course")
        assert state["back"] == [] and state["filter"] == "" and state["selected"] == [], state
        assert state["favorites"] == [str(other)], state
        session.call("pickerDo", "open", other)
        until(picker, lambda s: s["directory"] == str(other) and len(s["names"]) == 60, "picker elsewhere")
        session.call("pickerDo", "filter", "folder5")
        session.call("pickerDo", "select", "1")
        session.call("pickerDo", "hidden", "")
        assert main_state() == before, (main_state(), before)

        # The explorer moves on; the picker stays where it is.
        explorer("go", str(course))
        until(main_state, lambda s: s["location"] == str(course), "explorer in the course")
        assert picker()["directory"] == str(other) and picker()["filter"] == "folder5", picker()
        saved = preferences.read_bytes()
        assert stored()["location"] == str(course), stored()

        # Cancel changes nothing, and the next picker starts over.
        assert session.call("click", "Cancel").strip() == "true"
        until(picker, lambda s: s is None, "picker closed")
        assert session.state()["course"] == str(course), session.state()["course"]
        assert main_state()["location"] == str(course)
        session.call("pickFolder")
        state = until(picker, lambda s: s["directory"] == str(course), "reopened in the course")
        assert state["back"] == [] and state["filter"] == "" and not state["hidden"], state
        session.call("key", "16777216")     # Escape cancels too.
        until(picker, lambda s: s is None, "escape")

        session.accepted("click", "folderButton")
        until(picker, lambda s: s["directory"] == str(course), "picker from the toolbar")
        session.accepted("click", "folderButton")
        until(picker, lambda s: s is None, "outside click dismisses the picker")
        assert session.state()["course"] == str(course)

        session.call("pickFolder")
        until(picker, lambda s: s["directory"] == str(course), "picker for accepting a folder")
        session.call("pickerDo", "open", course / "CM")
        until(picker, lambda s: s["directory"] == str(course / "CM"), "picker in CM")
        assert session.call("click", "Open").strip() == "true"
        session.wait(lambda s: s["course"] == str(course / "CM"), "folder handed to the Workbench")
        assert picker() is None
        assert preferences.read_bytes() == saved, preferences.read_text()
    finally:
        process.terminate()
        process.wait(10)
        log.close()


def interruptions_scenario(session):
    """Nothing typed or asked is lost: a save under way, a change outside, a backend that stops."""
    def editor():
        return json.loads(session.call("editorState"))

    def until(condition, what):
        end = time.monotonic() + 20
        while not condition():
            assert time.monotonic() < end, (what, editor(), session.state()["notice"],
                                            session.first.read_text())
            time.sleep(POLL)

    def show(title):
        session.call("select", title, "single")
        session.wait(lambda s: f"## {title}" in s["editor"] and not s["dirty"], title)
        session.call("focusEditor")
        session.call("cursor", len(editor()["text"]))

    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "course open")

    # An operation asked for while typing is saved applies to what was selected then.
    show("Alpha")
    session.call("editThenOperate", " typed", "duplicate", "Gamma")
    until(lambda: session.first.read_text().count("first text typed") == 2, "typed, then duplicated")
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "settled")
    assert session.first.read_text().count("## Gamma") == 1

    # Ctrl+Z works from the structure, which has the keyboard.
    session.call("focusTree")
    session.call("keyWith", KEY_Z, CONTROL)
    until(lambda: session.first.read_text().count("first text typed") == 1, "undone from the tree")

    # A backend that stops is replaced, and the text it had not saved is written.
    show("Gamma")
    workers = [pid for pid in session.leftovers()
               if b"backend.py" in Path(f"/proc/{pid}/cmdline").read_bytes()]
    assert len(workers) == 1, workers
    os.kill(workers[0], 9)
    session.call("type", " survived")
    until(lambda: "third survived" in session.first.read_text(), "saved by the new backend")
    session.wait(lambda s: not s["dirty"] and s["thumbs"] >= 1, "taken up where it was")
    show("Gamma")

    # A change outside to the lines typed in: nothing is overwritten, the buffer then takes no more.
    session.call("type", " mine")
    session.first.write_text(session.first.read_text().replace("third survived", "theirs"))
    until(lambda: editor()["readOnly"], "conflict")
    before = editor()["text"]
    session.call("key", ord("X"))
    assert editor()["text"] == before and "theirs" in session.first.read_text()
    assert session.call("click", "Load the file").strip() == "true"
    until(lambda: "theirs" in editor()["text"] and not editor()["readOnly"], "file loaded")

    # A write that fails is said, keeps the text and is tried again at the next change.
    # What the stopped backend left is cleared: the dot must come from this failure.
    for label in ("diagnosticsButton", "Errors", "Clear the errors", "Close diagnostics", "Tools"):
        assert session.call("click", label).strip() == "true", label
        session.settle()
    before = session.state()["diagnostics"]
    assert before["dot"] != "#ff1744", ("no error before the write", before)
    session.first.parent.chmod(0o500)
    try:
        session.call("cursor", len(editor()["text"]))
        session.call("type", " held")
        state = session.wait(lambda s: any(item[1].startswith("Not saved") for item in s["problems"]),
                             "failed write said")
        assert not state["notice"], state["notice"]
        assert state["diagnostics"]["dot"] == "#ff1744", "a failed write is signalled"
        assert not state["diagnostics"]["visible"], "the popup stays closed"
    finally:
        session.first.parent.chmod(0o755)
    assert "held" not in session.first.read_text() and "held" in editor()["text"]
    session.call("type", " back")
    until(lambda: "held back" in session.first.read_text(), "written once possible")
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "settled")

    # A colour that starts a line has its square, left of the text.
    session.call("cursor", len(editor()["text"]))
    session.call("type", "\n\n#0f0 starts the line")
    if json.loads(session.call("folding"))["available"]:
        until(lambda: json.loads(session.call("folding"))["squares"] == ["#0f0"], "square")


def resources_scenario(session):
    """Resources watches files, opens folders from its menu and scrolls both views."""
    tools = session.directory / "resource-tools"
    tools.mkdir()
    opened_folder = tools / "opened"
    (tools / "xdg-open").write_text(f'#!/bin/sh\nprintf "%s\\n" "$1" > "{opened_folder}"\n')
    (tools / "xdg-open").chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    session.restart()

    def resources():
        return json.loads(session.call("resources"))

    content = session.first.parent / "content"
    content.mkdir(parents=True, exist_ok=True)
    (content / "0.txt").write_text("".join(f"line {n}\n" for n in range(120)))
    session.wait(lambda s: True, "window")
    session.call("set", "dockShare", "0.25")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    assert resources()["header"] == ["Resources", "CM1", "", 0], resources()["header"]
    few = session.until(
        lambda: (state if (state := resources())["bands"] and state["treeHeight"]
                 == len(state["bands"]) * state["rowHeight"] else None),
        "small list fits its content", 10, resources,
    )
    assert few["columns"] == 1 and few["height"] > few["treeHeight"], few
    for n in range(40):
        (content / f"file{n:02}.csv").write_text("a\n")
    wide_name = content / ("W" * 12 + ".csv")
    wide_name.write_text("a\n")
    session.until(lambda: str(wide_name) in resources()["rows"], "wide name listed", 10, resources)
    session.until(lambda: any(len(band) > 1 for band in resources()["bands"]),
                  "files share rows", 10, resources)
    session.call("set", "toolsShare", "0.15")
    session.until(lambda: resources()["columns"] == 1, "one column at narrow width", 10, resources)
    assert all(len(band) == 1 for band in resources()["bands"])
    session.call("set", "toolsShare", "0.28")
    session.until(lambda: resources()["columns"] > 1, "columns restored at normal width", 10, resources)

    session.accepted("rightClick", "resourcesHeader")
    session.accepted("pick", "Open in File Manager")
    session.until(lambda: opened_folder.is_file() and opened_folder.read_text().strip() == str(content),
                  "open the resource folder in the file manager", 5)

    end = time.monotonic() + 15
    while session.call("click", "0.txt").strip() != "true":
        assert time.monotonic() < end, "text file listed"
        time.sleep(POLL)
    while not json.loads(session.call("resources"))["textual"]:
        assert time.monotonic() < end, "text shown"
        time.sleep(POLL)
    session.settle()
    for name in ("resourceTree", "resourceViewer"):
        assert float(session.call("resourceWheel", name)) > 0, f"wheel over {name}"

    # A dropped file goes into the folder it is dropped on, which opens to show it selected.
    (content / "data").mkdir()
    outside = session.first.parent / "dropped file.csv"
    outside.write_text("a\n")
    nested = content / "data" / "outside.txt"
    session.until(lambda: str(content / "data") in resources()["rows"], "new directory watched", 10, resources)
    nested.write_text("external\n")
    session.until(lambda: str(nested) in resources()["rows"], "new file watched", 10, resources)
    renamed = nested.with_name("renamed.txt")
    nested.rename(renamed)
    session.until(lambda: str(renamed) in resources()["rows"] and str(nested) not in resources()["rows"],
                  "file renamed outside", 10, resources)
    renamed.unlink()
    session.until(lambda: str(renamed) not in resources()["rows"], "file removed outside", 10, resources)
    session.call("resourceKey", 0x01000010)     # Home
    end = time.monotonic() + 15
    while session.call("click", "data").strip() != "true":     # folds it
        assert time.monotonic() < end, "folder listed"
        time.sleep(POLL)
    session.settle()
    assert session.call("resourceDrop", "data", outside).strip() == str(content / "data")
    target = str(content / "data" / "dropped file.csv")
    while json.loads(session.call("resources"))["current"] != target:
        assert time.monotonic() < end, session.call("resources")
        time.sleep(POLL)
    assert Path(target).is_file() and outside.is_file()

    # Del trashes the selection while the pointer is over the panel, and only then.
    delete = 0x01000007
    session.call("focusEditor")
    session.call("hover", "notice")
    session.call("key", delete)
    session.quiet(0.5)
    assert Path(target).is_file(), "Del outside the panel"
    session.call("hover", "resourceTree")
    assert session.call("keyboardIn", "ResourcePane").strip() == "true", "keyboard over the panel"
    session.call("key", delete)
    end = time.monotonic() + 15
    while Path(target).exists():
        assert time.monotonic() < end, "Del over the panel"
        time.sleep(POLL)
    session.call("hover", "notice")
    assert session.call("keyboardIn", "EditorPane").strip() == "true", "the editor has the keyboard again"


def colors_scenario(session, shots=None):
    """Squares beside colour values: the source is left alone until the picker is applied."""
    def state():
        return json.loads(session.call("colorState"))

    def editor():
        return json.loads(session.call("editorState"))

    def values():
        return [square["value"] for square in state()["squares"]]

    def until(condition, what):
        end = time.monotonic() + 15
        while not condition():
            assert time.monotonic() < end, (what, state(), editor())
            time.sleep(POLL)

    session.wait(lambda s: True, "window")
    for model, color, expected in (
            ("#abc", (1, 0, 0, 1), "#f00"), ("#ABCDEF", (0, 0.5, 1, 1), "#0080FF"),
            ("#abc", (1, 0, 0, 0.5), "#ff000080"), ("#11223344", (1, 0, 0, 1), "#ff0000ff"),
            ("rgb(0, 128, 255)", (1, 0, 0, 1), "rgb(255, 0, 0)"),
            ("rgb(0, 128, 255)", (1, 0, 0, 0.5), "rgba(255, 0, 0, 0.5)"),
            ("rgb(0 128 255)", (1, 0, 0, 0.5), "rgb(255 0 0 / 0.5)"),
            ("RGBA(10,20,30,50%)", (10 / 255, 20 / 255, 30 / 255, 0.25), "RGBA(10,20,30,25%)"),
            ("rgb(0%, 50%, 100%)", (1, 0, 0, 1), "rgb(100%, 0%, 0%)"),
            ("hsl(120, 50%, 40%)", (1, 0, 0, 1), "hsl(0, 100%, 50%)"),
            ("hsl(120deg 50% 40%)", (0, 0, 1, 1), "hsl(240deg 100% 50%)")):
        assert session.call("notate", model, *color).strip() == expected, (model, color, expected,
                                                                          session.call("notate", model, *color))

    source = ('## Alpha\n\n[red]{style="color: #ff0000; background: rgb(0, 128, 255)"} and '
              'hsl(120, 50%, 40%)\n\n[link](#fab) issue #100 [id]{#add} a#bcd &#123;\n\n'
              '::: {.fragment}\ncss { color: #0f08 }\n:::\n')
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    session.call("focusEditor")
    session.call("edit", 0, 1000, json.dumps(source.rstrip("\n")))
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "saved")
    expected = ["#ff0000", "rgb(0, 128, 255)", "hsl(120, 50%, 40%)", "#0f08"]
    until(lambda: values() == expected, "squares")
    session.quiet(1)
    written = session.first.read_text()
    assert editor()["text"] == source.rstrip("\n") and source in written, "the source is untouched"
    for square in state()["squares"]:       # each in the room just before its value
        assert abs(square["y"] - square["textY"]) < 14 and 0 < square["textX"] - square["x"] <= 14, square
    if shots:
        session.grab(shots / "colors.png")

    # Opening and cancelling leaves the text, the text selection and the cursor.
    at = editor()["raw"].index("red")
    session.call("selectRange", at, at + 3)
    assert session.call("clickSquare", "#ff0000").strip() == "true"
    assert state()["open"] and state()["value"] == "#ff0000", state()
    if shots:
        session.grab(shots / "color-picker.png")
    session.call("pickerPress", "colorSquare", 0.5, 0.5)
    assert state()["value"] != "#ff0000" and editor()["text"] == source.rstrip("\n"), "preview only"
    session.call("hover", "slideFrame")
    assert session.call("keyboardIn", "PreviewPane").strip() == "false", "the panes leave the keyboard"
    session.call("hover", "notice")     # else Slide takes it once the picker is gone
    session.call("key", 0x01000000)     # Qt.Key_Escape
    now = editor()
    assert not state()["open"] and now["selected"] == "red" and session.first.read_text() == written, now
    assert session.call("keyboardIn", "EditorPane").strip() == "true", "the editor has the keyboard again"

    # So does it with a structure selected.
    session.call("selectRange", 0, 0)
    session.wait(lambda s: True, "structures")
    until(lambda: any(item["label"] == "fragment" for item in json.loads(session.call("structures"))), "bracket")
    box = next(item for item in json.loads(session.call("structures")) if item["label"] == "fragment")
    session.call("point", box["x"], box["y"], 1)
    assert editor()["block"], editor()
    session.call("clickSquare", "#0f08")
    session.call("key", 0x01000000)
    assert editor()["block"], "the structure stays selected"

    # The controls write in the notation of the value; Apply changes it alone.
    session.call("clickSquare", "rgb(0, 128, 255)")
    session.call("pickerPress", "hueSlider", 0, 0.5)
    assert state()["value"] == "rgb(255, 0, 0)", state()
    session.call("pickerPress", "alphaSlider", 0.5, 0.5)
    assert state()["value"].startswith("rgba(255, 0, 0, 0.5"), state()
    assert session.call("pipette", "echo", "#102030").strip() == "true", "pipette button"
    until(lambda: state()["value"].startswith("rgba(16, 32, 48, 0.5"), "pipette keeps the opacity")
    session.call("pipette", "false", "")
    until(lambda: state()["problem"], "pipette failure is said")
    session.call("pickerType", "rgb(1, 2, 3)")
    session.call("click", "Apply")
    changed = written.replace("rgb(0, 128, 255)", "rgb(1, 2, 3)")
    until(lambda: session.first.read_text() == changed, "applied")
    until(lambda: values()[1] == "rgb(1, 2, 3)", "square follows")
    session.call("undo", "false")
    until(lambda: session.first.read_text() == written and values() == expected, "one undo")
    session.call("undo", "true")
    until(lambda: session.first.read_text() == changed, "redo")
    session.call("undo", "false")
    until(lambda: session.first.read_text() == written, "undo again")

    # What was just typed is its own step.
    session.quiet(0.5)
    session.call("focusEditor")
    session.call("cursor", len(editor()["raw"]))
    session.call("type", "typed")
    session.call("clickSquare", "#ff0000")
    session.call("pickerType", "#00ff00")
    session.call("key", 0x01000004)     # Qt.Key_Return
    until(lambda: "#00ff00" in session.first.read_text() and "typed" in session.first.read_text(), "both")
    session.call("undo", "false")
    until(lambda: "#00ff00" not in session.first.read_text(), "colour undone")
    assert "typed" in session.first.read_text(), "the typing stays"
    session.quiet(0.5)

    # Squares follow their value when the text above changes or wraps.
    before = state()["squares"][0]["y"]
    session.call("edit", 2, 0, json.dumps("one\ntwo\n\n"))
    until(lambda: state()["squares"] and state()["squares"][0]["y"] > before + 30, "moved down")
    session.call("edit", 2, 0, json.dumps("word " * 40 + "#123abc\n\n"))
    until(lambda: "#123abc" in values(), "wrapped line")
    session.stable(state)
    for square in state()["squares"]:
        assert abs(square["y"] - square["textY"]) < 14 and abs(square["textX"] - square["x"]) <= 14, square


def folding_scenario(session, shots=None):
    """Folding hides lines and nothing else: text, file and operations keep the whole structure."""
    def editor():
        return json.loads(session.call("editorState"))

    def folding():
        return json.loads(session.call("folding"))

    def guides():
        return {item["label"]: item for item in reversed(json.loads(session.call("structures")))}

    def until(condition, what):
        end = time.monotonic() + 15
        while not condition():
            assert time.monotonic() < end, (what, folding(), editor())
            time.sleep(POLL)

    def saved():
        session.wait(lambda s: not s["dirty"] and not s["inFlight"], "saved")

    def arrow(label):
        item = guides()[label]
        session.call("point", item["arrowX"], item["headY"], LEFT_BUTTON)
        session.stable(folding)

    def position(line, column=0):
        return sum(len(part) + 1 for part in source.split("\n")[:line]) + column

    fragment = '::: {.fragment}\none\ncss: #0f08\n:::'
    source = ('## Alpha\n\nbefore\n\n:::: {.columns}\n::: {.column width="50%"}\n' + fragment
              + '\n:::\n::::\n\n```python\nx = 1\ny = 2\n```\n\nafter #aabbcc')
    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"] == "## Alpha\n\nfirst text\n", "slide source")
    session.call("focusEditor")
    session.call("edit", 0, 1000, json.dumps(source))
    saved()
    until(lambda: "fragment" in guides() and "code · python" in guides() and folding()["squares"], "guides")
    assert folding()["available"]
    full = folding()
    on_disk = session.first.read_text()
    head = 6                        # line of the fragment, in the buffer

    # The arrow folds: the lines are out of sight, the numbers are those of the file.
    arrow("fragment")
    until(lambda: folding()["folds"], "folded")
    state = folding()
    start = state["folds"][0]
    assert state["chips"] == [{"line": start, "count": 3, "y": state["chips"][0]["y"],
                               "error": False}], state
    assert json.loads(session.call("foldSuffix", start)) == {
        "marker": "…", "closing": ":::", "afterMarker": True, "label": False,
    }
    assert state["numbers"] == [n for n in full["numbers"] if not start < n <= start + 3], (state, full)
    assert state["height"] < full["height"] and state["squares"] == ["#aabbcc"], state
    assert editor()["text"] == source and not editor()["selected"] and session.first.read_text() == on_disk
    if shots:
        session.call("point", guides()["column"]["x"], guides()["column"]["y"], 0)
        session.grab(shots / "folded.png")

    # The cursor never steps into hidden lines.
    session.call("cursor", position(head, len("::: {.fragment}")))
    session.call("key", RIGHT)
    assert editor()["cursor"] == position(head + 4), editor()
    session.call("key", LEFT)
    assert editor()["cursor"] == position(head, len("::: {.fragment}")), editor()
    session.call("key", DOWN)
    assert position(head + 4) <= editor()["cursor"] < position(head + 5) and folding()["folds"], editor()
    session.call("key", UP)
    assert editor()["cursor"] < position(head + 1), editor()

    # The ellipsis selects the whole structure, and a second click leaves it; only the triangle opens.
    assert session.call("clickFold", start).strip() == "true"
    until(lambda: editor()["selected"] == fragment, "selected from the suffix")
    assert editor()["block"] and folding()["folds"] == [start], (editor(), folding())
    if shots:
        session.grab(shots / "selected.png")
    assert session.call("clickFold", start).strip() == "true"
    until(lambda: not editor()["selected"], "left by a second click")
    assert folding()["folds"] == [start], folding()
    arrow("fragment")
    until(lambda: not folding()["folds"], "opened")
    assert folding()["numbers"] == full["numbers"] and folding()["height"] == full["height"], folding()

    # On the first line of an inner structure, the guide of the outer one still selects it, and the
    # triangle of the inner one still folds.
    inner, outer = guides()["fragment"], guides()["column"]
    session.call("point", outer["x"] - 1, inner["headY"], LEFT_BUTTON)
    assert editor()["selected"].startswith("::: {.column") and not folding()["folds"], (editor(), folding())
    session.call("key", ESCAPE)
    arrow("fragment")
    until(lambda: folding()["folds"] == [start], "the triangle folds beside the outer guide")
    arrow("fragment")
    until(lambda: not folding()["folds"], "and opens")

    # Delete at the end of the header and Backspace after the fold open it, and write nothing.
    for cursor, key in ((position(head, len("::: {.fragment}")), DELETE), (position(head + 4), BACKSPACE)):
        session.call("cursor", position(2))
        arrow("fragment")
        until(lambda: folding()["folds"], "folded again")
        session.call("cursor", cursor)
        session.call("key", key)
        until(lambda: not folding()["folds"], "opened by the key")
        assert editor()["text"] == source, editor()

    # Nested folds are independent.
    session.call("cursor", position(2))
    arrow("fragment")
    arrow("columns")
    until(lambda: len(folding()["folds"]) == 2, "both folded")
    assert [chip["count"] for chip in folding()["chips"]] == [7], folding()
    arrow("columns")
    until(lambda: folding()["folds"] == [start], "the inner one stays")

    # The keyboard menu folds every structure shown, including nested ones.
    session.call("cursor", position(head + 2))
    session.call("sourceMenu")
    session.accepted("pick", "Fold all code")
    until(lambda: len(folding()["folds"]) == 4, "all folded")
    assert [chip["count"] for chip in folding()["chips"]] == [7, 3], folding()
    code_line = folding()["chips"][-1]["line"]
    assert json.loads(session.call("foldSuffix", code_line))["closing"] == "```"
    assert editor()["text"] == source and editor()["cursor"] < position(3 + 2), editor()
    session.call("sourceMenu")
    session.accepted("pick", "Unfold all code")
    until(lambda: not folding()["folds"], "all opened")
    assert folding()["numbers"] == full["numbers"], folding()
    session.call("cursor", position(2))
    arrow("fragment")

    # Lines added above: the fold follows its structure, and the squares their value.
    session.call("edit", 2, 1, json.dumps("before\nmore\nstill more\n"))
    until(lambda: folding()["folds"] == [start + 2] and [c["line"] for c in folding()["chips"]] == [start + 2],
          "followed")
    saved()
    session.quiet(1)
    assert folding()["folds"] == [start + 2], folding()
    session.call("edit", 2, 3, json.dumps("before\n"))
    until(lambda: folding()["folds"] == [start], "back")
    saved()

    # Another slide and back: folded as it was left.
    session.call("select", "Beta", "single")
    session.wait(lambda s: "## Beta" in s["editor"], "other slide")
    assert not folding()["folds"]
    session.call("select", "Alpha", "single")
    until(lambda: folding()["folds"] == [start], "restored")
    assert editor()["text"] == source

    # A search result inside opens it.
    session.call("focusEditor")
    session.call("cursor", 0)
    session.call("findInSource", "one")
    until(lambda: not folding()["folds"] and editor()["selected"] == "one", "search opens")

    # Commands on a folded header take the whole structure.
    session.call("cursor", position(2))
    arrow("fragment")
    until(lambda: folding()["folds"], "folded")
    session.call("cursor", position(head, 3))
    # History merges what is typed at one place within 3 s: the duplication must be its own step.
    session.quiet(3)
    session.call("keyWith", KEY_D, CONTROL)
    until(lambda: editor()["text"].count(fragment) == 2, "duplicated whole")
    assert folding()["folds"] == [start], folding()
    saved()
    session.call("undo", "false")
    until(lambda: editor()["text"] == source and folding()["folds"] == [start], "undone, still folded")
    session.call("focusEditor")
    session.call("cursor", position(head, 3))
    session.call("keyWith", KEY_X, CONTROL)
    until(lambda: "one" not in editor()["text"] and not folding()["folds"], "cut whole")
    saved()
    session.call("undo", "false")
    until(lambda: editor()["text"] == source, "restored by undo")
    saved()

    # An error Q2 finds in hidden lines is marked; coming back, that structure is left open.
    broken = source.replace("css: #0f08", "css { color }")
    session.call("edit", 0, 1000, json.dumps(broken))
    saved()
    session.call("cursor", position(2))
    arrow("fragment")
    until(lambda: [chip["error"] for chip in folding()["chips"]] == [True], "marked")
    session.call("select", "Beta", "single")
    session.wait(lambda s: "## Beta" in s["editor"], "other slide")
    session.call("select", "Alpha", "single")
    until(lambda: editor()["text"] == broken and "fragment" in guides(), "back")
    session.quiet(1.5)
    assert not folding()["folds"], folding()


def columns_scenario(session):
    """Contact Sheet: one column per presentation, scrolled and dragged across with the pointer."""
    def columns():
        return json.loads(session.call("columns"))

    def column(label):
        return next(view for view in columns()["views"] if view["title"] == label)

    def until(condition, what):
        return session.wait(lambda s: condition(s, columns()), what)

    course = session.course
    long = "---\nformat: revealjs\n---\n" + "".join(f"\n## Slide {n:02}\n\ntext\n" for n in range(40))
    for name in ("CM3", "CM4", "CM5"):
        (course / "CM" / name).mkdir()
        (course / "CM" / name / "index.qmd").write_text(long if name == "CM3" else f"---\nformat: revealjs\n---\n\n## {name} only\n")
    # Two presentations sharing one _quarto.yml, which also gives them their format.
    several = course / "CM/CM6"
    several.mkdir()
    (several / "_quarto.yml").write_text("format: revealjs\n")
    (several / "a.qmd").write_text("## Sigma\n")
    (several / "b.qmd").write_text("## Tau\n\n<!--\n## Hidden\n-->\n\n## Upsilon\n")
    sources = {path: path.read_bytes() for path in course.rglob("*.qmd")}
    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    original = session.first.read_text()

    # The sides folded, the Overview takes the whole window.
    session.call("set", "structureOpen", "false")
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    session.call("set", "overviewShare", "0.8")
    session.call("mode", "sheet")
    until(lambda s, c: len(c["views"]) == 7, "one column per presentation")
    # A long name on the left, then a narrow window: the switch keeps to the middle.
    for width in (1500, 720):
        session.call("resize", width)
        for text in ("", "A notice far too long for the room left of the switch. " * 6):
            session.call("set", "statusNotice", json.dumps(text))
            session.until(lambda: json.loads(session.call("modeSwitch"))[2] == width, "resized", 10)
            session.settle()
            session.stable(lambda: (session.call("modeSwitch"), session.call("barSides")))
            left, size, window = json.loads(session.call("modeSwitch"))
            assert window == width and abs(left + size / 2 - window / 2) <= 1, (left, size, window)
            start, end, room = json.loads(session.call("barSides"))
            assert start <= left and end >= left + size, (start, left, size, end)
            assert not text or room >= 100, ("a message has no room left", room)
    session.call("set", "statusNotice", json.dumps(""))
    session.call("resize", 1100)
    session.until(lambda: json.loads(session.call("widths"))["window"] == 1100, "resized", 10)
    board = session.stable(columns)
    first, second, third = (view["title"] for view in board["views"][:3])
    assert board["content"] > board["width"] and board["board"] == 0, board
    assert [view["x"] for view in board["views"]] == [n * board["views"][1]["x"] for n in range(7)], board
    assert all(view["width"] >= 279 for view in board["views"]), board
    names = ["CM1", "CM2", "CM3", "CM4", "CM5", "CM6 · a", "CM6 · b"]
    assert [view["heading"] for view in board["views"]] == names, board
    assert [view["detail"] for view in board["views"]][-2:] == ["CM/CM6/a.qmd", "CM/CM6/b.qmd"], board
    assert [view["slides"] for view in board["views"]][1:] == [1, 40, 1, 1, 1, 2], board
    assert [view["active"] for view in board["views"]] == [True] + [False] * 6, board
    assert column("CM6 · b")["rows"] == ["Tau", "Hidden", "Upsilon"], board
    # Folded documents show their slides too.
    assert "Delta" in column(second)["rows"] and "Welcome" in column(first)["rows"], board

    # The first thumbnail gives this column its native slide aspect ratio.
    def third_pictured():
        sources = json.loads(session.call("pictures"))["sources"]
        return any(source.startswith("Slide 00=") for source in sources)

    session.until(third_pictured, "third column has its first thumbnail", 60)
    session.stable(columns)

    # Each column scrolls by itself; a sideways wheel moves the board.
    session.call("wheel", third, 0, -480)
    until(lambda s, c: column(third)["y"] > 0, "vertical wheel")
    assert column(first)["y"] == 0 and column(second)["y"] == 0 and columns()["board"] == 0, columns()
    scrolled = column(third)["y"]
    session.call("wheel", second, -240, 0)
    until(lambda s, c: c["board"] > 0, "sideways wheel")
    assert column(third)["y"] == scrolled, columns()
    pixels = json.loads(session.call("wheelPacket", third, 0, -48, 0, 0, "Mouse"))
    assert pixels["after"] - pixels["before"] == 48, pixels
    mixed = json.loads(session.call("wheelPacket", third, 0, -15, -64, 0, "Unknown"))
    assert abs(mixed["after"] - mixed["before"] - 41.6) < 1e-6, mixed
    scrolled = column(third)["y"]
    pixels = json.loads(session.call("wheelPacket", second, -60, 0, 0, 0, "Mouse"))
    assert pixels["across"] == 60 and pixels["before"] == pixels["after"], pixels

    # Selection, header, context menu and keyboard.
    session.call("pressRow", first, "Alpha", "false")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "row selected")
    session.call("pressRow", second, second, "false")
    session.wait(lambda s: s["doc"] == str(session.second) and s["selection"] == ["doc"], "header selects")
    session.call("pressRow", first, "Gamma", "true")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "right click selects")
    assert session.call("click", "Duplicate").strip() == "true", "context menu"
    session.wait(lambda s: session.first.read_text().count("## Gamma") == 2, "duplicate from the menu")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo")
    assert column(third)["y"] == scrolled, "scroll kept over rebuilds"
    # Each mode is found as it was left after a round trip through the switch.
    kept, selected = columns(), session.state()["selection"]
    for label in ("Editor", "Overview (Ctrl+Shift+O)"):
        assert session.call("click", label).strip() == "true", label
        session.settle()
    session.stable(columns)
    assert columns() == kept and session.state()["selection"] == selected, (kept, columns())

    # A drag into another column, onto a slide then onto its header.
    for target, ratio in (("Delta", 0.25), (second, 0.5)):
        session.call("pointerDrag", first, "Alpha", second, target, ratio)
        session.wait(lambda s: "## Alpha" in session.second.read_text()
                     and "## Alpha" not in session.first.read_text(), f"drop on {target}")
        text = session.second.read_text()
        assert (text.index("## Alpha") < text.index("## Delta")) == (target == "Delta"), text
        session.call("undo", "false")
        session.wait(lambda s: session.first.read_text() == original
                     and "## Alpha" not in session.second.read_text(), "undo of the drop")

    # The header button folds the blocks of every presentation, then unfolds them.
    assert session.call("click", "Fold all").strip() == "true", "fold button"
    until(lambda s, c: "Alpha" not in column(first)["rows"], "all folded")
    assert "Intro" in column(first)["rows"] and len(columns()["views"]) == 7, columns()
    assert session.call("click", "Unfold all").strip() == "true", "unfold button"
    until(lambda s, c: "Alpha" in column(first)["rows"], "all unfolded")

    # The presentations of Overview: every one of the project.
    assert {path: path.read_bytes() for path in sources} == sources, "the edits above are all undone"
    session.call("set", "structureOpen", "true")
    session.settle()
    assert not json.loads(session.call("widths"))["tree"], "no left column in Overview"
    session.stable(columns)

    def project():
        return json.loads(session.call("project"))

    assert [entry[0] for entry in project()] == names, project()
    active = session.state()["doc"]
    session.call("toggleDisplayed", "CM5")
    until(lambda s, c: len(c["views"]) == 6 and s["doc"] == active, "hidden without activating")
    session.call("toggleDisplayed", "CM5")
    until(lambda s, c: len(c["views"]) == 7 and s["doc"] == active, "shown without activating")
    session.call("pressRow", "CM5", "CM5 only", "false")
    until(lambda s, c: s["editor"].startswith("## CM5 only") and c["board"] > 0, "chosen from the column")
    board = columns()
    fifth = column("CM5")
    assert board["board"] <= fifth["x"] and fifth["x"] + fifth["width"] <= board["board"] + board["width"] + 1, board
    assert fifth["active"] and not column("CM1")["active"], board
    assert [entry[0] for entry in project() if entry[1]] == ["CM5"], project()
    # The cursor goes from one column to the next.
    session.call("walk", "1")
    session.wait(lambda s: s["doc"] == str(several / "a.qmd") and s["primary"] == "s1", "next column")
    session.call("walk", "-1")
    session.wait(lambda s: s["editor"].startswith("## CM5 only"), "and back")
    choose(session, "CM6 · b")
    session.wait(lambda s: s["doc"] == str(several / "b.qmd"), "the other one of the context")
    session.call("pressRow", "CM6 · b", "Upsilon", "false")
    session.wait(lambda s: s["editor"].startswith("## Upsilon"), "a slide of it")

    # Edit shows the tree of the active presentation alone; each mode is found as it was left.
    kept, selected = columns(), session.state()["selection"]
    assert session.call("click", "Editor").strip() == "true"
    state = session.wait(lambda s: s["editor"].startswith("## Upsilon"), "tree again")
    assert state["doc"] == str(several / "b.qmd") and not {"course", "document"} & {row[0] for row in state["rows"]}, state["rows"]
    assert "Welcome" not in titles(state) and "Upsilon" in titles(state), state["rows"]
    assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
    session.settle()
    session.stable(columns)
    assert columns() == kept and session.state()["selection"] == selected, (kept, columns())
    # A presentation is come back to where it was left.
    session.call("pressRow", "CM1", "Alpha", "false")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "elsewhere")
    choose(session, "CM6 · b")
    session.wait(lambda s: s["editor"].startswith("## Upsilon"), "back where it was left")

    # The tree keeps its scroll, away from the selection, over a round trip through Overview.
    choose(session, "CM3")
    session.wait(lambda s: s["editor"].startswith("## Slide 00"), "the long one")
    assert session.call("click", "Editor").strip() == "true"
    session.settle()
    position = int(session.call("treeScroll", "900"))
    assert position > 500, position
    for label in ("Overview (Ctrl+Shift+O)", "Editor"):
        assert session.call("click", label).strip() == "true", label
        session.settle()
        session.stable(lambda: session.call("treeScroll", "0") if label == "Editor" else session.call("columns"))
    assert int(session.call("treeScroll", "0")) == position, (position, session.call("treeScroll", "0"))
    assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"

    session.call("resize", 720)
    session.call("set", "toolsOpen", "true")
    session.until(lambda: json.loads(session.call("widths"))["window"] == 720, "resized", 10)
    session.settle()
    session.stable(columns)
    widths = json.loads(session.call("widths"))
    assert not widths["tree"] and widths["tools"] >= 212 and columns()["width"] >= 280, (widths, columns())
    assert {path: path.read_bytes() for path in sources} == sources, "navigating changed a source"


STRUCTURED = """---
title: Deck
format: revealjs
---

## intro {#intro}

<!-- kept with Part one -->
# Part one

## Alpha

{{< meta title >}} and [a link](#intro)

## Beta {#beta}

![](content/image/pixel.png)

::: {.columns}
::: {.column}
nested
:::
:::

<!-- BLOC: Wrap -->

# Part two

## Question

::: {.quiz}
choices

::: {.answer}
yes
:::
:::

## Delta

<!-- /BLOC -->

# Part three

## Epsilon
"""

CTRL, SHIFT, ALT = 0x04000000, 0x02000000, 0x08000000
ESCAPE, DELETE, UP, DOWN, CONTROL_KEY = 0x01000000, 0x01000007, 0x01000013, 0x01000015, 0x01000021
LEFT, RIGHT = 0x01000012, 0x01000014


def drag_appearance(session, document, title, compact=False):
    def ready():
        visual = json.loads(session.call("dragAppearance", document, title))
        return visual if visual and visual["picture"] else None

    visual = session.until(ready, "live drag preview", 5, lambda: session.call("dragAppearance", document, title))
    width, height = visual["picture"]
    source_width, source_height = visual["source"]
    assert visual["dimmed"] and not visual["enabled"] and 0 < visual["opacity"] < 1, visual
    assert 0 < width <= source_width + 1 and 0 < height <= source_height + 1, visual
    assert abs(height - width * source_height / source_width) <= 1, visual
    if compact:
        assert width <= 220 and height <= 110, visual
    for offset, size, gap in zip(visual["offset"], visual["size"], (14, 16)):
        assert abs(offset - gap) <= 1 or -size - gap - 1 <= offset <= 0, visual


def structure_scenario(session):
    """Sections, clipboard, ranges and drag and drop in the Contact Sheet: exact sources, one undo step each."""
    course = session.course
    deck = session.first
    deck.write_text(STRUCTURED)
    other = session.second
    other.write_text("---\nformat: revealjs\n---\n" + "".join(f"\n## Slide {n:02}\n\ntext\n" for n in range(60)))
    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    session.call("set", "overviewShare", "0.8")
    session.call("mode", "sheet")

    def view():
        return json.loads(session.call("structure"))

    def rows(label="Deck"):
        return next(item for item in json.loads(session.call("columns"))["views"] if item["title"] == label)["rows"]

    def until(condition, what):
        return session.wait(lambda s: condition(view()), what)

    def press(title, modifiers=0, document="Deck"):
        session.call("pressWith", document, title, modifiers)

    def pick(title):
        press(title)
        until(lambda v: v["selected"] == [title], f"{title} selected")

    def key(code, modifiers=0):
        session.call("keyWith", code, modifiers)

    def command(letter):
        key(ord(letter), CTRL)

    def written(condition, what):
        session.wait(lambda s: condition(deck.read_text()), what)
        return deck.read_text()

    def undone(expected=STRUCTURED):
        command("Z")
        written(lambda text: text == expected, "one undo step restores the exact source")

    def order(text):
        return [line.lstrip("# ").split(" {")[0] for line in text.splitlines() if line.startswith("#")]

    def outline(text):
        return sorted(line for line in text.splitlines() if line.strip())

    until(lambda v: rows() and "Part three" in rows(), "column")

    # A section, told by its title slide, is copied with everything in it, comment, shortcode and
    # nested divs included.
    pick("Part one")
    assert view()["covered"], "what a section carries is known"
    command("C")
    session.until(lambda: "## Beta {#beta}" in session.call("systemClipboard"), "system clipboard", 10)
    assert deck.read_text() == STRUCTURED
    pick("Epsilon")
    command("V")
    text = written(lambda text: text.count("# Part one") == 2, "pasted")
    assert text.startswith(STRUCTURED.rstrip("\n")), "a paste at the end leaves what was there as it was"
    assert "## Beta {#beta-2}" in text and text.count("nested") == 2 and text.count("{{< meta title >}}") == 2, text
    undone()
    command_redo = CTRL | SHIFT
    key(ord("Z"), command_redo)
    written(lambda now: now == text, "redo")
    undone()

    # A cut writes nothing and dims its rows; its paste is one step.
    pick("Part one")
    command("X")
    until(lambda v: v["cut"] and v["cut"][0] == "Part one", "cut rows told")
    assert deck.read_text() == STRUCTURED
    key(ESCAPE)
    until(lambda v: not v["cut"], "Esc gives the cut up")
    command("X")
    until(lambda v: v["cut"], "cut again")
    # Onto itself: refused, nothing written.
    command("V")
    session.wait(lambda s: "itself" in str(s["problems"]), "refused")
    assert deck.read_text() == STRUCTURED
    pick("Part three")
    command("V")
    moved = written(lambda text: order(text).index("Part one") > order(text).index("Epsilon"), "moved")
    assert outline(moved) == outline(STRUCTURED), "a cut and paste neither adds nor loses a line"
    until(lambda v: "Part one" in rows() and not v["cut"], "where it went")
    undone()

    # Shift extends slide by slide from the anchor, and back.
    pick("Alpha")
    for expected in (["Alpha", "Beta"], ["Alpha", "Beta", "Wrap"]):
        key(RIGHT, SHIFT)
        until(lambda v: v["selected"] == expected, f"range {expected}")
    assert {"Part two", "Quiz · Question", "Delta"} <= set(view()["covered"]), view()
    key(LEFT, SHIFT)
    until(lambda v: v["selected"] == ["Alpha", "Beta"], "range shrinks")
    key(ESCAPE)
    until(lambda v: v["selected"] == ["Alpha"], "Esc keeps one")

    # Ctrl gathers elements of several kinds; deleted and restored in one step.
    press("Wrap", CTRL)
    press("Epsilon", CTRL)
    until(lambda v: sorted(v["selected"]) == ["Alpha", "Epsilon", "Wrap"], "several kinds")
    key(DELETE)
    written(lambda text: "Alpha" not in text and "Wrap" not in text and "Epsilon" not in text
            and "Beta" in text and "# Part three" in text, "deleted")
    undone()

    # Slides added outside the application renumber every node: the selection keeps its slides.
    pick("Alpha")
    press("Epsilon", CTRL)
    until(lambda v: v["selected"] == ["Alpha", "Epsilon"], "two")
    outside = STRUCTURED.replace("## intro", "## added\n\n## intro")
    deck.write_text(outside)
    until(lambda v: "added" in rows() and v["selected"] == ["Alpha", "Epsilon"], "followed, not renumbered")
    key(DELETE)
    written(lambda text: "added" in text and "intro" in text and "Alpha" not in text and "Epsilon" not in text,
            "the slides chosen are deleted")
    undone(outside)
    deck.write_text(STRUCTURED)
    until(lambda v: "added" not in rows(), "as before")

    # Drop targets: refused ones say why and draw no line.
    for source, target, ratio, reason in (("Part three", "Alpha", 0.2, "change section"),
                                          ("Part one", "Beta", 0.8, "into itself")):
        session.call("dragHold", "Deck", source, "Deck", target, ratio)
        now = view()
        assert now["dragging"] and reason in now["label"] and now["lines"] == 0 and now["line"] is None, now
        session.call("release", 0)
        until(lambda v: not v["dragging"], "released")
        assert deck.read_text() == STRUCTURED, "an invalid drop writes nothing"

    # A section is its title slide: a drop after it goes beside that slide.
    session.call("dragHold", "Deck", "Epsilon", "Deck", "Part one", 0.8)
    now = view()
    assert now["line"] == ["Part one", True, 0] and now["lines"] == 1 and now["label"].startswith("Move 1 item"), now
    drag_appearance(session, "CM/CM1/index.qmd", "Epsilon")
    # Ctrl tells a copy from a move while held; Esc gives the drag up.
    session.call("keyDown", CONTROL_KEY)
    until(lambda v: v["label"] == "Copy 1 item", "copy announced")
    session.call("keyUp", CONTROL_KEY)
    until(lambda v: v["label"].startswith("Move"), "move again")
    key(ESCAPE)
    until(lambda v: not v["dragging"], "given up")
    session.call("release", 0)
    session.quiet(0.5)          # nothing must be written
    assert deck.read_text() == STRUCTURED

    assert json.loads(session.call("dragAppearance", "", "")) is None
    pick("Alpha")
    press("Beta", CTRL)
    session.call("dragHold", "Deck", "Alpha", "CM2", "CM2", 0.5)
    assert view()["label"].startswith("Move 2 items"), view()
    drag_appearance(session, "CM/CM1/index.qmd", "Alpha", compact=True)
    session.call("release", 0)
    session.wait(lambda s: all("## " + title in other.read_text() for title in ("Alpha", "Beta")),
                 "both slides transferred")
    command("Z")
    session.wait(lambda s: deck.read_text() == STRUCTURED and "## Alpha" not in other.read_text(),
                 "multiple transfer undone")

    # An external change during a drag gives it up.
    session.call("dragHold", "Deck", "Epsilon", "Deck", "Alpha", 0.2)
    assert view()["dragging"]
    deck.write_text(outside)
    until(lambda v: not v["dragging"], "drag given up on an external change")
    session.call("release", 0)
    session.quiet(0.5)
    assert deck.read_text() == outside
    deck.write_text(STRUCTURED)
    until(lambda v: "added" not in rows(), "as before")

    # A section moves whole; a slide is copied with Ctrl, onto its own place too.
    session.call("dragHold", "Deck", "Part three", "Deck", "Part one", 0.1)
    assert view()["line"] == ["Part one", False, 0], view()
    session.call("release", 0)
    text = written(lambda text: order(text).index("Part three") < order(text).index("Part one"), "section moved")
    assert outline(text) == outline(STRUCTURED) and order(text)[1:3] == ["Part three", "Epsilon"], text
    undone()
    session.call("dragHold", "Deck", "Epsilon", "Deck", "Epsilon", 0.8)
    session.call("release", CTRL)
    written(lambda text: text.count("## Epsilon") == 2, "copied beside itself")
    undone()

    # Alt and the arrows: a slide goes down into the next section, under its title. Refused when it
    # would leave a comment first in the deck, which adds an empty slide.
    pick("intro")
    key(DOWN, ALT)
    session.wait(lambda s: "empty slide" in str(s["problems"]), "refused")
    assert deck.read_text() == STRUCTURED
    bare = STRUCTURED.replace("<!-- kept with Part one -->\n", "")
    deck.write_text(bare)
    session.wait(lambda s: s["tree"] and s["tree"]["children"][1]["start"] == 7, "read again")
    pick("intro")
    key(DOWN, ALT)
    written(lambda text: order(text)[:2] == ["Part one", "intro"], "into the section")
    undone(bare)
    deck.write_text(STRUCTURED)
    session.wait(lambda s: "kept with" in deck.read_text() and s["tree"]["children"][1]["start"] == 7, "as before")

    # The last slide of a section goes down past the block that follows it.
    pick("Beta")
    key(DOWN, ALT)
    text = written(lambda text: text.index("<!-- /BLOC -->") < text.index("## Beta") < text.index("# Part three"),
                   "past the block")
    assert outline(text) == outline(STRUCTURED), text
    undone()

    # A section hidden from its row stays a section.
    pick("Part one")
    session.call("pressRow", "Deck", "Part one", "true")
    assert session.call("click", "Hide section").strip() == "true", "menu entry"
    text = written(lambda text: "<!--\n# Part one" in text, "hidden")
    session.wait(lambda s: s["tree"]["children"][1]["kind"] == "section"
                 and len(s["tree"]["children"][1]["children"]) == 3, "still a section")
    undone()

    # The menu offers what fits the selection.
    def menu():
        return [entry for entry in json.loads(session.call("menuEntries")) if entry != "-"]

    pick("Alpha")
    command("C")
    session.wait(lambda s: "Copied" in s["notice"], "copied")
    assert menu() == ["New slide here", "Cut", "Copy", "Paste", "Duplicate", "Move up", "Move down",
                      "Group into a block", "Rename", "Hide slide", "Delete"], menu()
    pick("Wrap")
    assert {"Paste inside", "Remove block markers"} <= set(menu()), menu()
    press("Alpha", CTRL)
    until(lambda v: len(v["selected"]) == 2, "two")
    assert not {"Rename", "Paste inside", "Remove block markers"} & set(menu()), menu()
    press("Deck")
    session.wait(lambda s: s["selection"] == ["doc"], "header")
    assert menu() == ["New slide here", "Paste at the end"], menu()
    command("A")
    until(lambda v: v["selected"] == ["intro", "Part one", "Wrap", "Part three"], "everything")

    # Paste inside a block, by its menu.
    pick("Wrap")
    session.call("pressRow", "Deck", "Wrap", "true")
    assert session.call("click", "Paste inside").strip() == "true", "menu entry"
    text = written(lambda text: text.count("## Alpha") == 2, "pasted inside")
    assert text.index("## Delta") < text.rindex("## Alpha") < text.index("<!-- /BLOC -->"), text
    undone()

    # What is copied is pasted into another presentation too.
    pick("Alpha")
    command("C")
    press("Slide 00", document="CM2")
    session.wait(lambda s: s["doc"] == str(other), "other presentation")
    before = other.read_bytes()
    command("V")
    session.wait(lambda s: "## Alpha" in other.read_text(), "pasted into the other one")
    assert deck.read_text() == STRUCTURED
    command("Z")
    session.wait(lambda s: other.read_bytes() == before, "one step")

    # A drag held at the foot of a column scrolls it.
    session.call("dragFoot", "CM2", "Slide 00")
    session.until(lambda: next(item for item in json.loads(session.call("columns"))["views"]
                               if item["title"] == "CM2")["y"] > 200, "scrolled by the drag", 10)
    key(ESCAPE)
    session.call("release", 0)
    until(lambda v: not v["dragging"], "over")
    assert other.read_bytes() == before and deck.read_text() == STRUCTURED


def diagnostics_scenario(session):
    """Diagnostics is anchored in both modes, copies both tabs, and never opens on a failure."""
    def diagnostics():
        return session.state()["diagnostics"]

    def press(label):
        session.accepted("click", label)
        session.settle()

    def aligned(panel):
        assert panel["visible"] and panel["y"] > panel["top"], panel
        assert abs(panel["x"] + panel["width"] - panel["right"]) < 1, panel
        assert 0 <= panel["x"] and panel["x"] + panel["width"] <= panel["windowSize"][0], panel
        assert panel["y"] + panel["height"] <= panel["windowSize"][1], panel
        assert panel["edges"] and max(panel["edges"]) <= panel["x"] + panel["width"], panel

    session.wait(lambda s: True, "window")
    opened(session)
    original = session.first.read_text()
    state = session.state()
    assert not state["diagnostics"]["visible"], state["diagnostics"]
    assert session.call("controlGeometry", "diagnosticsSplitter").strip() == ""
    assert state["layout"]["dockAt"][1] + state["dock"]["height"] == state["diagnostics"]["windowSize"][1] - 4

    for render_state, text, color in (
            ("ok", "rendered", ""), ("running", "rendering", "#7ca7cf"),
            ("ok", "Warning: a", "#cfa468"), ("error", "Error: b", "#ff1744")):
        session.call("fakeLog", render_state, json.dumps(text))
        state = session.wait(lambda s: s["diagnostics"]["dot"] == color, "diagnostics indicator")
        assert not state["diagnostics"]["visible"], state["diagnostics"]

    def pane_geometry(state):
        layout = state["layout"]
        return {key: layout[key] for key in ("editor", "preview", "resources", "overview",
                                             "editorAt", "previewAt", "resourcesAt", "dockAt")}

    # A real failed render leaves the panes, the active tab and the editor's focus alone.
    for tools in ("true", "false"):
        session.call("set", "toolsOpen", tools)
        session.accepted("click", "qmdSource")
        session.settle()
        before = session.state()
        session.first.write_text("---\nformat: [revealjs\n---\n\n## Broken\n")
        state = session.wait(lambda s: s["render"] == "error" and s["problems"], "compile error")
        assert pane_geometry(state) == pane_geometry(before), (pane_geometry(before), pane_geometry(state))
        assert state["dock"] == before["dock"], (before["dock"], state["dock"])
        panel = state["diagnostics"]
        assert not panel["visible"] and panel["kind"] == before["diagnostics"]["kind"]
        assert panel["log"][0] >= 1 and panel["errors"] == [1, 0] and panel["dot"] == "#ff1744", panel
        assert state["problems"][0][1].startswith("Render failed (CM1"), state["problems"]
        assert session.call("keyboardIn", "EditorPane").strip() == "true"
        session.first.write_text(original)
        session.wait(lambda s: s["render"] == "ok" and not s["problems"], "render recovered")

    log = "Warning: a\nWarning: b\nError: c\n" + "\n".join(f"Render output line {n}" for n in range(80))
    session.call("fakeLog", "ok", json.dumps(log))
    session.call("report", "Not saved: full disk", "error")
    session.call("report", "Not saved: full disk", "error")
    for n in range(40):
        session.call("report", f"Warning {n}", "warning")
    before = session.state()
    assert before["diagnostics"]["log"] == [1, 2] and before["diagnostics"]["errors"] == [1, 40]
    assert before["problems"][-1][2] == 2

    press("diagnosticsButton")
    aligned(diagnostics())
    assert session.state()["layout"] == before["layout"]
    session.call("diagnosticsScroll", "true")
    session.until(lambda: json.loads(session.call("diagnosticsScroll", "false"))[0] > 0,
                  "diagnostics scrolls", 3, lambda: session.call("diagnosticsScroll", "false"))
    press("Copy diagnostics")
    assert session.call("systemClipboard").strip() == log
    press("Errors")
    session.call("diagnosticsScroll", "true")
    session.until(lambda: json.loads(session.call("diagnosticsScroll", "false"))[0] > 0,
                  "diagnostics scrolls", 3, lambda: session.call("diagnosticsScroll", "false"))
    press("Copy diagnostics")
    copied = session.call("systemClipboard")
    assert "Not saved: full disk  ×2" in copied and "Warning 39" in copied, copied
    session.call("key", 0x01000000)     # Escape
    assert not diagnostics()["visible"]

    session.call("mark")
    for mode in ("true", "false"):
        session.call("set", "overview", mode)
        press("diagnosticsButton")
        aligned(diagnostics())
        assert diagnostics()["kind"] == "errors"
        press("diagnosticsButton")
        assert not diagnostics()["visible"]
    assert session.call("same").strip() == "true"

    session.call("resize", 720)
    session.call("resizeHeight", 480)
    session.settle()
    press("diagnosticsButton")
    aligned(diagnostics())
    press("Clear the errors")
    assert diagnostics()["errors"] == [0, 0] and diagnostics()["log"] == [1, 2]
    press("Close diagnostics")
    assert not diagnostics()["visible"]

    session.call("set", "dockKind", json.dumps("log"))
    session.persisted()
    assert "diagnosticsShare" not in json.loads(session.call("persisted"))
    session.restart()
    state = session.wait(lambda s: s["render"] == "ok", "restored")
    assert state["dock"]["kind"] == "assistant", state["dock"]
    assert state["diagnostics"]["kind"] == "errors" and not state["diagnostics"]["visible"], state["diagnostics"]
    assert session.first.read_text() == original


def presentations_scenario(session):
    """A project of independent lectures, then one of them opened alone."""
    first, second = session.first.parent, session.second.parent
    for folder, name in ((first, "only-one"), (second, "only-two")):
        (folder / "style").mkdir()
        (folder / "style/own.scss").write_text(f".{name} {{ color: red; }}\n")
    (second / "content/second.csv").write_text("c\n")
    session.second.write_text(session.second.read_text() + "\n## Epsilon\n\nFurther reading\n")
    original = session.first.read_text()

    def view():
        return json.loads(session.call("presentations"))

    def until(condition, what):
        end = time.monotonic() + 20
        while not condition(view()):
            assert time.monotonic() < end, (what, view())
            time.sleep(POLL)
        return view()

    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    state = until(lambda v: v["resources"] == str(first / "content") and "only-one" in v["classes"], "first")
    assert state["shown"] and state["name"] == "CM1" and state["all"] == ["CM1", "CM2"], state
    assert "only-two" not in state["classes"], state
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "a slide of the first")
    terminal = bool(session.env.get("QML_IMPORT_PATH"))
    if terminal:
        session.call("newTerminal")
        session.wait(lambda s: s["dock"]["terminals"] == 1 and s["dock"]["pid"] > 0, "terminal", 20)

    # Typing not yet written is saved before the other presentation is shown.
    session.call("type", "typed ")
    choose(session, "CM2")
    session.wait(lambda s: s["doc"] == str(session.second) and s["editor"].startswith("## Delta"), "second")
    assert "typed ## Gamma" in session.first.read_text(), session.first.read_text()
    session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 1, "render of the second")
    state = until(lambda v: v["resources"] == str(second / "content") and "only-two" in v["classes"], "its own")
    assert "only-one" not in state["classes"] and state["name"] == "CM2", state

    # An undo reaching the presentation left behind says so.
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original, "undo from the second")
    until(lambda v: v["notice"] == "Undone in CM1.", "said")

    if terminal:
        # A terminal opened in the first presentation stays there.
        where = session.directory / "pwd"
        session.call("shellText", f"pwd > {where}\n")
        end = time.monotonic() + 10
        while not where.is_file() or not where.read_text():
            assert time.monotonic() < end, "terminal"
            time.sleep(POLL)
        assert where.read_text().strip() == str(first), where.read_text()

    choose(session, "CM1")
    session.wait(lambda s: s["doc"] == str(session.first) and s["editor"].startswith("## Gamma"),
                 "back where it was left")

    # Both modes share the presentation; Overview still shows every document.
    assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
    state = until(lambda v: v["overview"], "overview")
    assert state["name"] == "CM1" and state["columns"] == 2, state
    first_track, second_track = "CM/CM1/index.qmd", "CM/CM2/index.qmd"
    session.call("mode", "timeline")
    session.call("pressRow", second_track, second_track, "false")
    session.wait(lambda s: s["editor"].startswith("## Delta"), "selection restored from a track header")
    session.call("pressRow", second_track, "Epsilon", "false")
    session.wait(lambda s: s["editor"].startswith("## Epsilon"), "second presentation's own slide")
    session.call("pressRow", first_track, first_track, "false")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "first track restores its slide")

    # A block is a structural selection and keeps its presentation's preview target.
    gamma = json.loads(session.call("previewState"))["slide"]
    session.call("pressRow", first_track, "Intro", "false")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro"), "block selection")
    choose(session, "CM2")
    session.wait(lambda s: s["editor"].startswith("## Epsilon"), "top bar uses the same history")
    session.call("pressRow", first_track, first_track, "false")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro"), "track restores the selected block")
    assert json.loads(session.call("previewState"))["slide"] == gamma
    session.call("mode", "sheet")
    assert json.loads(session.call("previewState"))["slide"] == gamma
    assert session.call("click", "Editor").strip() == "true"
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro"), "same block in the editor")

    session.persisted()
    session.restart()
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro") and s["render"] == "ok", "block resumed")
    assert json.loads(session.call("previewState"))["slide"] == gamma
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "slide to remember")
    choose(session, "CM2")
    session.wait(lambda s: s["editor"].startswith("## Epsilon"), "inactive presentation resumed after restart")

    # Change an inactive presentation, so its remembered position must be resolved on return.
    moved = original.replace("## Gamma\n\nthird\n\n", "").replace("## Welcome", "## Gamma\n\nthird\n\n## Welcome")
    session.first.write_text(moved)
    session.call("set", "overview", "true")
    session.call("mode", "timeline")
    session.until(lambda: [r["title"] for r in overview(session)["views"][0]["rows"]].index("Gamma")
                  < [r["title"] for r in overview(session)["views"][0]["rows"]].index("Welcome"),
                  "inactive timeline moved")
    session.call("pressRow", first_track, first_track, "false")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "moved slide restored by identity")
    choose(session, "CM2")
    session.first.write_text(moved.replace("## Gamma\n\nthird\n\n", ""))
    session.until(lambda: all(r["title"] != "Gamma" for r in overview(session)["views"][0]["rows"]),
                  "inactive slide removed")
    session.call("pressRow", first_track, first_track, "false")
    session.wait(lambda s: s["editor"].startswith("## Welcome"), "nearest slide after deletion")
    session.first.write_text(original)
    session.call("set", "overview", "false")
    session.wait(lambda s: "Gamma" in titles(s), "source restored")
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "Gamma selected again")

    # A presentation opened alone: nothing to choose, the same slide.
    session.call("openFolder", first)
    session.wait(lambda s: s["course"] == str(first) and s["editor"].startswith("## Gamma"), "alone")
    state = view()
    assert not state["shown"] and state["all"] == ["CM1"], state


def interrupted_presentations_scenario(session):
    """A presentation left while its save fails, or while it renders; then what a restart brings back."""
    first, second = session.first.parent, session.second.parent
    session.second.write_text("---\nformat: revealjs\n---\n\n## Delta\n\nd\n\n## Epsilon\n\ne\n\n## Zeta\n\nz\n")
    original = session.first.read_text()

    # q2 as installed, but waiting while a file says so, for a render of the text holding SLOW.
    hold, held = session.directory / "hold", session.directory / "held"
    tools = session.directory / "bin"
    tools.mkdir()
    (tools / "q2").write_text(f"""#!/bin/sh
if [ "$1" = render ] && grep -q SLOW "$2"; then
    touch "{held}"
    while [ -e "{hold}" ]; do sleep 0.1; done
fi
exec "{shutil.which('q2')}" "$@"
""")
    (tools / "q2").chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    session.restart()

    def view():
        return json.loads(session.call("presentations"))

    def until(condition, what):
        end = time.monotonic() + 30
        while not condition():
            assert time.monotonic() < end, (what, view(), session.state()["problems"])
            time.sleep(POLL)

    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok", "first render")
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "a slide of the first")

    # The folder refuses writes: the selector and rows of other presentations
    # in Overview both keep the active document open.
    first.chmod(0o500)
    try:
        for leave in ("selector", "row"):
            session.call("type", f"{leave} ")
            if leave == "selector":
                choose(session, "CM2")
            else:
                session.call("set", "overview", "true")
                session.call("mode", "sheet")
                session.settle()
                session.call("pressRow", "CM2", "Delta", "false")
            state = session.wait(lambda s: any(p[1].startswith("Not saved") for p in s["problems"])
                                 and not s["inFlight"], f"failed save by the {leave}")
            session.quiet(1)
            state = session.state()
            assert state["doc"] == str(session.first) and f"{leave} " in state["editor"], state["editor"]
            assert view()["name"] == "CM1" and session.first.read_text() == original, view()
            session.call("set", "overview", "false")
    finally:
        first.chmod(0o700)
    choose(session, "CM2")
    session.wait(lambda s: s["doc"] == str(session.second), "left once saved")
    assert "selector row " in session.first.read_text() or "row selector " in session.first.read_text(), \
        session.first.read_text()
    # All its thumbnails first: the renders held below would leave them unfinished.
    session.wait(lambda s: s["render"] == "ok" and s["editor"].startswith("## Delta") and s["thumbs"] == 3, "second")

    def parsed(text):
        """The structure of the first has taken up, or dropped, a change made outside."""
        session.until(lambda: ("SLOW" in session.call("treeText", session.first)) == text, "read again")

    # A render of the first still running while the second is shown: each keeps its own result.
    for outcome in ("ok", "error"):
        hold.touch()
        held.unlink(missing_ok=True)
        broken = "---\nformat: [revealjs\n---\n\n## SLOW\n"
        session.first.write_text(original + "\n## SLOW\n" if outcome == "ok" else broken)
        parsed(True)
        choose(session, "CM1")
        until(held.exists, "render of the first under way")
        session.wait(lambda s: s["render"] == "running", "running")
        choose(session, "CM2")
        session.wait(lambda s: s["doc"] == str(session.second), "gone before the result")
        before = session.state()
        assert before["render"] == "ok", before["render"]
        hold.unlink()
        # The result of the first has arrived: only then does the second's own state mean something.
        session.until(lambda: session.call("renderOf", session.first).strip() == outcome, "result of the first", 30)
        if outcome == "ok":
            session.wait(lambda s: s["render"] == "ok", "second rendered after")
        else:
            session.wait(lambda s: any("Render failed (CM1" in p[1] for p in s["problems"]), "failure of the first")
            session.wait(lambda s: s["render"] == "ok", "second unaffected")
        state = session.state()
        log = view()["log"]
        assert state["render"] == "ok" and state["diagnostics"]["log"][0] == 0, state["diagnostics"]
        assert str(second) in log and str(first) not in log, log
        assert state["thumbs"] == 3 and titles(state).count("SLOW") <= 1, state["thumbs"]
    session.first.write_text(original)
    parsed(False)

    # The last presentation and slide come back, after a close and after a kill.
    session.call("select", "Zeta", "single")
    session.wait(lambda s: s["editor"].startswith("## Zeta"), "a later slide")
    session.call("close")
    session.process.wait(10)
    session.start()
    session.wait(lambda s: s["doc"] == str(session.second) and s["editor"].startswith("## Zeta"), "after closing")
    assert view()["name"] == "CM2", view()
    choose(session, "CM1")
    session.wait(lambda s: s["doc"] == str(session.first), "the first again")
    session.call("select", "Second", "single")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Second -->"), "a block")
    session.persisted()
    session.restart()
    state = session.wait(lambda s: s["doc"] == str(session.first)
                         and s["editor"].startswith("<!-- BLOC: Second -->"), "the block after a kill")
    choose(session, "CM2")
    session.wait(lambda s: s["editor"].startswith("## Zeta"), "the other one kept")


def execution_scenario(session):
    """Code cells run for "Render with execution" alone, once: everything else leaves them out."""
    calls, tools = session.directory / "renders", session.directory / "bin"
    tools.mkdir()
    # q2 as installed, noting what each render is asked for. The decks hold no cell: none is needed.
    (tools / "q2").write_text(f"""#!/bin/sh
if [ "$1" = render ]; then
    case " $* " in *" --no-execute "*) echo "skip $2" ;; *) echo "run $2" ;; esac >> "{calls}"
fi
exec "{shutil.which('q2')}" "$@"
""")
    (tools / "q2").chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    session.restart()
    session.wait(lambda s: True, "window")
    opened(session)

    def renders():
        return [line.split()[0] for line in calls.read_text().splitlines()] if calls.is_file() else []

    def after(action, what, expected="skip"):
        """The renders `action` leads to, once the last of them is over."""
        before = len(renders())
        action()
        session.until(lambda: len(renders()) > before, what, 30)
        session.wait(lambda s: s["render"] == "ok" and not s["dirty"] and not s["inFlight"], what)
        session.quiet(1)        # none of another kind follows
        session.wait(lambda s: s["render"] == "ok", what)
        assert set(renders()[before:]) == {expected}, (what, renders()[before:])

    assert set(renders()) == {"skip"}, renders()
    after(lambda: session.call("keyWith", 0x01000034, 0x04000000), "Ctrl+F5", "run")
    after(lambda: session.call("key", 0x01000034), "F5")
    after(lambda: session.call("type", "typed "), "saved after typing")
    after(lambda: choose(session, "CM2"), "another presentation")
    after(lambda: (session.first.write_text(session.first.read_text() + "\n## Outside\n\no\n"),
                   choose(session, "CM1")), "back, changed outside")
    after(lambda: (session.second.write_text("---\nformat: revealjs\n---\n\n## Delta\n\nd2\n"),
                   session.first.write_text(session.first.read_text() + "\nmore\n")), "outside change of the one shown")
    # Overview, its modes and the pictures of every presentation: nothing is run for them.
    session.call("set", "overview", "true")
    for mode in ("timeline", "sheet", "timeline"):
        session.call("mode", mode)
        session.settle()
    pictured(session)
    session.quiet(1)
    session.call("set", "overview", "false")
    assert renders().count("run") == 1, renders()
    session.persisted()
    assert "runs" not in json.loads(session.call("persisted"))
    after(session.restart, "resumed")


def shutdown_scenario(session):
    """Closing while a presentation renders or loads leaves no process behind, at once."""
    cache = session.directory / "xdg/cache"
    # The two ways a window ends: the user closes it (Quickshell then kills the backend outright), or
    # it is signalled (the backend only sees its pipe close).
    by_user = lambda: session.call("close")
    by_signal = lambda: session.process.terminate()

    def closed(close, what):
        close()
        session.process.wait(10)
        # Well under the 10 s the backend gave a worker nothing interrupted.
        session.until(lambda: not session.leftovers(), f"processes left while {what}", 3, session.leftovers)

    def ended(pid):
        try:
            return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] == "Z"
        except OSError:
            return True

    def browsing():
        return any(b"chromium" in Path(f"/proc/{pid}/cmdline").read_bytes() for pid in session.leftovers())

    # A page that never starts Reveal: Chromium is waited for, 15 s.
    (session.first.parent / "never.html").write_text(
        "<script>Object.defineProperty(window, 'Reveal', {get: () => undefined, set: () => {}});</script>\n")
    session.first.write_text("---\nformat:\n  revealjs:\n    include-in-header: never.html\n---\n\n## Never\n")
    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.until(lambda: list(cache.rglob("index.html")) and browsing(), "page being loaded", 30)
    session.quiet(1)        # into the wait for Reveal, which nothing tells
    assert session.state()["render"] == "running", session.state()["render"]
    closed(by_signal, "a page loads")

    # q2 still at work, with a process of its own, as when it runs code.
    tools, child = session.directory / "bin", session.directory / "child"
    tools.mkdir()
    (tools / "q2").write_text(f"""#!/bin/sh
if [ "$1" = render ]; then
    sleep 600 &
    echo $! > "{child}"
    wait
fi
exec "{shutil.which('q2')}" "$@"
""")
    (tools / "q2").chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    for close, how in ((by_user, "closed"), (by_signal, "signalled")):
        child.unlink(missing_ok=True)
        session.start()         # the course comes back and is rendered again
        session.until(lambda: child.is_file() and child.read_text().strip(), "q2 at work", 30)
        pid = int(child.read_text())
        try:
            closed(close, f"q2 renders, {how}")
            session.until(lambda: ended(pid), f"the process q2 had started, {how}", 3)
        finally:
            if not ended(pid):
                os.kill(pid, 9)


def signin_scenario(session):
    """The user's shell in a tab, and signing in from one with a stand-in provider: no account, no network."""
    tools = session.directory / "bin"
    tools.mkdir()
    calls, answer = session.directory / "calls", session.directory / "answer"
    # Every sign-in command goes through python3 and provider_login.py; the rest is left alone.
    (tools / "python3").write_text(f"""#!/bin/sh
case $2 in */src/assistant/providers/provider_login.py) ;; *) exec "{sys.executable}" "$@" ;; esac
echo "$3 $4" >> "{calls}"
case $4 in
    status) exit 0 ;;
    browser) exec sleep 600 ;;
    terminal) while [ ! -f "{answer}" ]; do sleep 0.05; done; code=$(cat "{answer}"); rm "{answer}"; exit "$code" ;;
esac
""")
    (tools / "python3").chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    # The user's shell, which records how it is started.
    shells = session.directory / "shells"
    (tools / "user-shell").write_text(f"""#!/bin/sh
echo "$* $SHELL" >> "{shells}"
exec /bin/sh "$@"
""")
    (tools / "user-shell").chmod(0o755)
    session.env["SHELL"] = str(tools / "user-shell")
    session.restart()

    def called():
        return calls.read_text().splitlines() if calls.is_file() else []

    def state():
        return json.loads(session.call("signInState"))

    def reached(phase, what):
        session.until(lambda: state()["phase"] == phase, what, 20, state)
        return state()

    def waiting(count, provider):
        session.until(lambda: called().count(f"{provider} terminal") == count, "sign-in command running", 20, called)

    session.wait(lambda s: True, "empty window")
    # The model list finds no login: the assistant offers to sign in.
    # The button becomes visible before the assistant dock finishes laying it out.
    def sign_in_geometry():
        return session.call("controlGeometry", "Sign in").strip()

    session.until(sign_in_geometry, "sign-in offered", 30)
    assert session.stable(sign_in_geometry), "sign-in button disappeared"
    assert session.call("click", "Sign in").strip() == "true", "sign-in button missing"
    reached("browser", "browser sign-in")
    assert state()["tabs"] == [], "no terminal before it is asked for"
    session.accepted("click", "Continue in Terminal")
    waiting(1, "claude")
    now = reached("terminal", "terminal sign-in")
    assert called() == ["claude browser", "claude terminal"], called()
    assert now["kind"] == "terminal" and now["open"], now
    assert [tab["title"] for tab in now["tabs"]] == ["Claude sign-in"], "that session alone, no shell beside it"
    session.until(lambda: state()["tabs"][0]["focused"], "keyboard in the terminal", 10, state)
    terminal = state()["tabs"][0]
    assert terminal["fill"] == "#0c0c0c" and terminal["scheme"] == "QuartoWorkbench", terminal

    answer.write_text("0")
    now = reached("ready", "signed in")
    assert called()[-1] == "claude status" and now["successes"]["claude"] == 1, (called(), now)
    assert now["tabs"][0]["finished"] and now["tabs"][0]["code"] == 0, now

    # Folded dock, the other provider: it unfolds. A command that fails is not checked.
    session.call("click", "Fold (Ctrl+`)")
    session.until(lambda: not state()["open"], "dock folded", 10, state)
    session.call("signInInTerminal", "codex")
    waiting(1, "codex")
    now = state()
    assert now["open"] and now["tabs"][-1]["title"] == "Codex sign-in" and now["tabs"][-1]["selected"], now
    answer.write_text("3")
    now = reached("failed", "refused sign-in")
    assert now["tabs"][-1]["code"] == 3 and "codex status" not in called(), (now, called())

    # Closing the tab of a sign-in under way abandons it.
    session.call("signInInTerminal", "codex")
    waiting(2, "codex")
    session.call("closeTerminal", len(state()["tabs"]) - 1)
    reached("failed", "abandoned sign-in")
    runtime = session.directory / "run"
    session.until(lambda: len(list(runtime.glob("quarto-workbench-terminal.*"))) <= 1, "result files", 10)

    # No sign-in went through the user's shell; a new terminal tab is that shell, interactive.
    assert not shells.exists(), shells.read_text()
    session.call("newTerminal")
    session.until(shells.exists, "the user's shell started", 10, state)
    session.until(lambda: shells.read_text() == f"-i {tools / 'user-shell'}\n", "interactive shell", 10,
                  shells.read_text)
    assert not state()["tabs"][-1]["finished"], state()


# On 32 threads the whole run stops shortening at 6, where the longest scenario sets its length.
JOBS = max(1, min(6, (os.cpu_count() or 4) // 4))
# Copies of a real project start without its render caches: every render is a first one.
CACHES = (".quarto", "_qwb")


def digests(folder):
    return {path: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(folder.rglob("*"))
            if path.is_file() and not set(CACHES) & set(path.relative_to(folder).parts)}


def restructure(session, path):
    """Sections of a real presentation cut, copied, moved and deleted, each taken back by one undo."""
    source = session.course / path
    original = source.read_bytes()
    lines = sorted(line for line in original.decode().splitlines() if line.strip())
    state = session.state()
    blocks = [node["title"] for node in state["tree"]["children"] if node["kind"] == "block"]
    if len(blocks) < 3:
        print(f"project: {path}: fewer than three blocks, not restructured")
        return
    first, second, last = blocks[0], blocks[1], blocks[-1]

    def press(title, modifiers=0, count=1):
        session.call("pressWith", path, title, modifiers)
        session.wait(lambda s: len(s["selection"]) == count, f"{title} selected")

    def done(what, check):
        session.wait(lambda s: source.read_bytes() != original, what)
        text = source.read_bytes().decode()
        assert check(sorted(line for line in text.splitlines() if line.strip())), (path, what)
        session.wait(lambda s: s["render"] == "ok" and not s["inFlight"], f"render after {what}", 180)
        assert not session.state()["problems"], (path, what, session.state()["problems"])
        session.call("keyWith", ord("Z"), CTRL)
        session.wait(lambda s: source.read_bytes() == original, f"{what} undone, to the byte")
        session.wait(lambda s: s["render"] == "ok", "render after undo", 180)

    # Cut and paste a folded block to the end: the same lines, elsewhere.
    session.call("foldRow", path, first)
    press(first)
    session.call("keyWith", ord("X"), CTRL)
    session.wait(lambda s: "Cut" in s["notice"], "cut")
    assert source.read_bytes() == original
    press(last)
    session.call("keyWith", ord("V"), CTRL)
    done("cut and paste", lambda now: now == lines)
    # Copy and paste, duplicate, delete two, drag one before another.
    press(first)
    session.call("keyWith", ord("C"), CTRL)
    session.wait(lambda s: "Copied" in s["notice"], "copy")
    press(last)
    session.call("keyWith", ord("V"), CTRL)
    done("copy and paste", lambda now: len(now) > len(lines))
    session.call("foldRow", path, first)
    press(second)
    session.call("keyWith", ord("D"), CTRL)
    done("duplicate", lambda now: len(now) > len(lines))
    press(first)
    press(last, CTRL, 2)
    session.call("keyWith", DELETE, 0)
    done("delete of two blocks", lambda now: len(now) < len(lines))
    session.call("foldRow", path, first)
    session.call("foldRow", path, second)
    session.call("dragHold", path, second, path, first, 0.1)
    session.call("release", 0)
    done("drag", lambda now: now == lines)
    session.call("foldRow", path, first)
    session.call("foldRow", path, second)
    print(f"project: {path}: restructured and restored ({len(blocks)} blocks)", flush=True)


def independent_counts(path):
    """(visible, hidden) of a presentation, counted from its file apart from the window."""
    sys.path.insert(0, str(CONFIG / "src/workbench/backend"))
    import qmd

    document = qmd.parse(path.read_text())
    slides = document.slides()
    hidden = sum(slide.hidden for slide in slides)
    titled = bool(qmd.front_matter_value(document.lines, document.body, "title"))
    return len(slides) - hidden + titled, hidden


def qualify_overview(session, paths):
    """On the real project, in Overview: counts, navigation, a transfer and live discovery."""
    def shown():
        return dict(json.loads(session.call("indicators")),
                    presentations=json.loads(session.call("shownState"))["count"])

    session.call("mode", "sheet")

    def counted(extra, what):
        files = [session.course / path for path in paths] + extra
        counts = [independent_counts(file) for file in files]

        def matches(now):
            expected = sorted(counts)
            found = sorted((deck["source"], deck["hidden"]) for deck in now["decks"])
            if found != expected:
                return None
            heads = [slide_count_label(deck) for deck in now["decks"]]
            total = f"{len(files)}/{len(files)}"
            return now if sorted(now["heads"]) == sorted(heads) and now["presentations"] == total else None

        return session.until(lambda: matches(shown()), what, 60, shown)

    found = counted([], "counts of the real project")
    print("project: indicators", found["presentations"], found["heads"], flush=True)

    # A block with pictures goes to another presentation, with its files; undo, redo, undo.
    source, destination = paths[0], paths[1]
    originals = digests(session.course)
    settings = {path: path.read_text() for path in originals
                if path.name in ("_metadata.yml", "_quarto.yml")}
    blocks = [node for node in json.loads(session.call("treeText", session.course / source))["tree"]["children"]
              if node["kind"] == "block"]
    block = blocks[min(2, len(blocks) - 1)]["title"]

    def moved():
        session.call("click", "Keep both")
        now = digests(session.course)
        return all(now.get(session.course / path) != originals[session.course / path]
                   for path in (source, destination))

    session.call("pointerDrag", source, block, destination, destination, 0.5)
    session.until(moved, "block transferred", 60)
    session.wait(lambda s: not s["inFlight"], "written")
    after = digests(session.course)
    counted([], "counts after the transfer")
    decks = {session.course / source, session.course / destination}
    added = after.keys() - originals.keys()
    for path in added:
        assert after[path] in originals.values(), path
    changed_settings = []
    for path in originals.keys() - decks:
        if after[path] == originals[path]:
            continue
        assert path in settings, path
        assert path.parent in (session.course / destination).parents, path
        changed_settings.append(path)
    assert len(changed_settings) <= 1, changed_settings
    for path in changed_settings:
        import project
        entries = project.yaml_list(path.read_text().splitlines(), "resources")
        old_entries = project.yaml_list(settings[path].splitlines(), "resources")
        declared = [entry for entry in entries if entry not in old_entries]
        assert declared and all(path.parent / entry in added for entry in declared), declared
        assert path.read_text() == project.declare_resources(settings[path], declared), path
    retained = after | {path: originals[path] for path in decks}
    session.call("undo", "false")
    session.until(lambda: digests(session.course) == retained, "transfer undone with resources retained", 60)
    counted([], "counts after undo")
    session.call("undo", "true")
    session.until(lambda: digests(session.course) == after, "transfer redone", 60)
    session.call("undo", "false")
    session.until(lambda: digests(session.course) == retained, "undone again", 60)
    print(f"project: “{block}” transferred with {len(after) - len(originals)} files, undone and redone",
          flush=True)

    # A presentation created and removed outside is listed and counted, then no longer.
    added = session.course / "src/QualificationOnly/fr.qmd"
    added.parent.mkdir()
    added.write_text("---\nformat: revealjs\n---\n\n## One\n\n## Two\n")
    counted([added], "presentation discovered")
    shutil.rmtree(added.parent)
    counted([], "presentation gone")

    # The selection survives the levels, and a double click opens a slide in the editor.
    node = next(node for node in blocks[1]["children"] if node["kind"] == "slide" and node["title"]
                and not node["quiz"] and not node["name"]) if len(blocks) > 1 else None
    if node:
        session.call("pressRow", source, node["title"], "false")
        session.wait(lambda s: s["doc"] == str(session.course / source) and len(s["selection"]) == 1, "selected")
        selected = session.state()["selection"]
        for mode in MODES[::-1]:
            session.call("mode", mode)
            session.settle()
            assert session.state()["selection"] == selected, mode
        session.call("doubleRow", source, node["title"])
        session.wait(lambda s: node["title"] in s["editor"] and not zoomed_overview(session), "slide in the editor")
        session.call("set", "overview", "true")
        session.settle()
    return retained


def qualify_timeline(session, paths):
    """The tracks of the real project: aligned, on one scale, pictured where the scroll stands."""
    def line():
        return json.loads(session.call("timelineState"))

    session.call("mode", "timeline")
    session.until(lambda: len(line()["tracks"]) == len(paths), "a track each", 30)
    shown = session.stable(line)
    for track in shown["tracks"]:
        assert all(cell["width"] > 0 for cell in track["cells"])
    session.call("watchGaps")
    for step in (0.25, 0.5, 0.75):
        session.call("scrollBoard", 0, step)
    pictured(session, "pictures of the tracks", 180)
    session.call("set", "timelineZoom", "6")
    low = session.stable(line)
    assert not any(cell["pictured"] and not cell["untimed"] for track in low["tracks"] for cell in track["cells"]), "blocks alone"
    session.call("set", "timelineZoom", "64")
    session.call("scrollBoard", 0, 0)
    print(f"project: timeline of {len(paths)} tracks, {[track['count'] for track in shown['tracks']]}; longest "
          f"gap over scrolls and zooms {float(session.call('longestGap')):.0f} ms", flush=True)


def project_scenario(session, project):
    """A copy of a real project: every presentation renders, both modes, narrow window, restart."""
    start = time.monotonic()
    session.course = session.directory / "courses" / project.name
    shutil.copytree(project, session.course, symlinks=True, ignore=shutil.ignore_patterns(*CACHES))
    sources = digests(session.course)
    print(f"project: {len(sources)} files copied and hashed in {time.monotonic() - start:.1f}s", flush=True)

    def view():
        return json.loads(session.call("presentations"))

    def rendered(path):
        session.wait(lambda s: s["doc"] == str(session.course / path) and s["render"] == "ok"
                     and s["thumbs"] >= 1, f"render of {path}", 180)
        assert not session.state()["problems"], (path, session.state()["problems"])

    session.wait(lambda s: True, "empty window")
    start = time.monotonic()
    session.call("openFolder", session.course)
    session.wait(lambda s: s["doc"], "project open", 180)
    paths, labels = view()["paths"], view()["all"]
    first = Path(session.state()["doc"]).relative_to(session.course).as_posix()
    for path in [first] + [name for name in paths if name != first]:
        if path != first:
            start = time.monotonic()
            choose(session, path)
        rendered(path)
        print(f"project: {path} ({view()['name']}) shown and rendered in {time.monotonic() - start:.1f}s",
              flush=True)

    active = session.state()["doc"]
    assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
    qualify_timeline(session, paths)
    measure_modes(session, "real project")
    start = time.monotonic()
    session.call("mode", "sheet")
    session.until(lambda: json.loads(session.call("pictures"))["ready"] >= 1, "a first picture", 120)
    first_picture = time.monotonic() - start
    shown = pictured(session, timeout=180)
    print(f"project: first picture {first_picture * 1000:.0f} ms, the {shown['rows']} on screen "
          f"{time.monotonic() - start:.1f} s", flush=True)
    session.call("watchGaps")
    for column in range(len(labels)):
        for step in (0.25, 0.5, 0.75):
            session.call("scrollBoard", column, step)
    print(f"project: longest interface gap over those scrolls {float(session.call('longestGap')):.0f} ms; cache "
          f"{cached(session)[0]} files {cached(session)[1] / 1e6:.1f} MB; memory {memory(session)}", flush=True)
    sheet = json.loads(session.call("sheetLayout"))
    assert sheet["sheets"] == len(paths) and len({cell["y"] for cell in sheet["cells"]}) >= 2, sheet["sheets"]
    print(f"project: {sheet['sheets']} contact sheets of {sheet['columns']} abreast, {sheet['width']:.0f} px", flush=True)
    views = session.stable(lambda: json.loads(session.call("columns")))["views"]
    assert [view["heading"] for view in views] == labels, views
    assert all(view["slides"] and view["width"] >= 279 for view in views), views
    print("project: slides per column", [view["slides"] for view in views])
    bar = json.loads(session.call("topBar"))
    print("project: top bar", bar["project"], "/", bar["presentation"], flush=True)
    assert bar["order"][0] < bar["order"][1] and bar["modes"][0] < bar["modes"][1], bar
    assert session.state()["doc"] == active, "Overview keeps the document"
    session.call("set", "toolsOpen", "false")
    for path in paths:
        if session.state()["doc"] != str(session.course / path):
            choose(session, path)
        rendered(path)
        restructure(session, path)
    if len(paths) > 1:
        sources = qualify_overview(session, paths)
    if session.state()["doc"] != active:
        choose(session, Path(active).relative_to(session.course).as_posix())
    session.wait(lambda s: s["doc"] == active and s["render"] == "ok", "back", 180)
    session.call("set", "toolsOpen", "true")
    assert session.call("click", "Editor").strip() == "true"
    session.settle()
    assert session.state()["doc"] == active, "Editor keeps the document"
    session.call("resize", 720)
    session.until(lambda: json.loads(session.call("widths"))["window"] == 720, "resized", 10)
    session.settle()
    widths = json.loads(session.call("widths"))
    assert widths["tree"] >= 200 and widths["tools"] >= 212, widths
    session.persisted()
    session.restart()
    session.wait(lambda s: s["doc"] == active and s["render"] == "ok", "restored", 180)
    now = digests(session.course)
    changed = {path for path in sources.keys() | now.keys() if sources.get(path) != now.get(path)}
    assert not changed, f"navigating changed the project: {sorted(changed)[:10]}"


# A centralized project: one Quarto context, its presentations under src/, shared resources beside.
CENTRAL = {
    "_quarto.yml": 'project:\n  type: default\n  output-dir: dist\n  render:\n    - "src/**/*.qmd"\n'
                   "format:\n  revealjs:\n    width: 1200\nresources:\n  - src/CM1/content/pixel.png\n",
    "_extensions/own/own.scss": ".shared-class { color: red; }\n",
    "src/CM1/fr.qmd": "---\ntitle: Cours un\n---\n\n## Alpha\n\n![](content/pixel.png)\n\n"
                      "## Beta\n\nfr\n\n![](docs/figure.png)\n\n{{< include content/part.qmd >}}\n",
    "src/CM1/en.qmd": "---\ntitle: Lecture one\n---\n\n## Alpha\n\nen\n\n## Gamma\n\nen\n",
    "src/CM1/content/part.qmd": "Included text.\n",
    "src/CM2/fr.qmd": "---\ntitle: Cours un\n---\n\n## Delta\n\nd\n\n## Epsilon\n\ne\n",
    "src/CM2/content/own.csv": "a\n",
    "src/notes.qmd": "---\nformat: html\n---\n\nNot slides.\n",
}


def central_scenario(session):
    """Presentations sharing one Quarto project: identity, rendering, resources and transfers."""
    course = session.directory / "courses/Central"
    for name, text in CENTRAL.items():
        (course / name).parent.mkdir(parents=True, exist_ok=True)
        (course / name).write_text(text)
    png(course / "src/CM1/content/pixel.png")
    (course / "src/CM1/docs").mkdir()
    png(course / "src/CM1/docs/figure.png")
    (course / "src/CM3").mkdir()
    fr, en, other = (course / "src" / name for name in ("CM1/fr.qmd", "CM1/en.qmd", "CM2/fr.qmd"))
    sources = digests(course)

    def view():
        return json.loads(session.call("presentations"))

    def until(condition, what):
        end = time.monotonic() + 20
        while not condition(view()):
            assert time.monotonic() < end, (what, view())
            time.sleep(POLL)
        return view()

    def show(path, title):
        choose(session, path.relative_to(course).as_posix())
        session.wait(lambda s: s["doc"] == str(path) and s["editor"].startswith("## " + title), str(path))

    def rendered(path, pages):
        session.wait(lambda s: s["doc"] == str(path) and s["render"] == "ok" and s["thumbs"] >= pages,
                     f"render of {path}", 60)

    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["doc"] == str(en) and s["render"] == "ok", "first render")
    # The fragment and the page are no presentations; alike titles and names are told apart by path.
    state = view()
    assert state["paths"] == ["src/CM1/en.qmd", "src/CM1/fr.qmd", "src/CM2/fr.qmd"], state
    assert state["all"] == ["Lecture one", "Cours un", "Cours un"], state
    assert state["name"] == "Lecture one" and state["path"] == "src/CM1/en.qmd", state
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "a slide of the English one")

    # Same folder: same resources; styles of the context.
    local = str(course / "src/CM1/content")
    until(lambda v: v["resources"] == local and "shared-class" in v["classes"], "English resources")
    show(fr, "Alpha")
    rendered(fr, 3)
    state = until(lambda v: v["resources"] == local, "shared resources")
    assert state["path"] == "src/CM1/fr.qmd", state
    session.call("select", "Beta", "single")
    session.wait(lambda s: s["editor"].startswith("## Beta"), "a slide of the French one")
    show(other, "Delta")
    rendered(other, 2)
    until(lambda v: v["resources"] == str(course / "src/CM2/content"), "its own")
    session.call("select", "Epsilon", "single")
    session.wait(lambda s: s["editor"].startswith("## Epsilon"), "a slide of the second")

    # Each is left on its slide.
    show(en, "Gamma")
    show(fr, "Beta")
    show(other, "Epsilon")

    # Renders of one context: each page stays, and a failure is the failing document's alone.
    pages = sorted(path.relative_to(session.directory / "xdg/cache").as_posix()
                   for path in (session.directory / "xdg/cache").rglob("*.html") if "_qwb" in path.parts)
    assert [page.split("/_qwb/")[1] for page in pages] == ["src/CM1/en.html", "src/CM1/fr.html",
                                                          "src/CM2/fr.html"], pages
    assert len({page.split("/_qwb/")[0] for page in pages}) == 1, pages
    assert digests(course) == sources, "navigating and rendering changed a source"
    source = en.read_text()
    show(en, "Gamma")
    en.write_text(source.replace("title: Lecture one", "title: Lecture one\nformat: [revealjs"))
    session.wait(lambda s: s["render"] == "error", "failure of the English one", 30)
    show(fr, "Beta")
    rendered(fr, 3)
    state = session.state()
    assert state["diagnostics"]["log"][0] == 0, state["diagnostics"]
    assert [problem[1].split(":")[0] for problem in state["problems"]] == ["Render failed (src · CM1 · en)"], state
    assert session.call("renderOf", en).strip() == "error"
    en.write_text(source)
    show(en, "Gamma")
    session.wait(lambda s: s["render"] == "ok" and not s["problems"], "recovered", 30)

    # What is chosen comes back after a restart.
    session.persisted()
    session.restart()
    session.wait(lambda s: s["doc"] == str(en) and s["editor"].startswith("## Gamma") and s["render"] == "ok",
                 "restored", 60)
    show(fr, "Beta")

    # A slide moves between presentations of one folder: nothing to copy.
    original = {path: path.read_text() for path in (fr, en, other, course / "_quarto.yml")}
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "slide with a picture")
    session.call("operate", "copy", json.dumps({"dstDoc": str(en), "target": "doc", "where": "after"}))
    session.wait(lambda s: s["doc"] == str(en) and en.read_text().count("content/pixel.png") == 1, "copied")
    assert fr.read_text() == original[fr] and (course / "_quarto.yml").read_text() == original[course / "_quarto.yml"]
    session.call("undo", "false")
    session.wait(lambda s: en.read_text() == original[en], "undone")

    # To another folder of the context: the picture follows, declared in the shared _quarto.yml.
    show(fr, "Alpha")
    session.call("operate", "move", json.dumps({"dstDoc": str(other), "target": "doc", "where": "after"}))
    session.wait(lambda s: s["doc"] == str(other) and "## Alpha" in other.read_text(), "moved")
    assert (course / "src/CM2/content/pixel.png").is_file() and "## Alpha" not in fr.read_text()
    assert "  - src/CM2/content/pixel.png\n" in (course / "_quarto.yml").read_text()
    session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 3, "render with the picture", 60)
    session.call("undo", "false")
    copied = course / "src/CM2/content/pixel.png"
    original[course / "_quarto.yml"] += "  - src/CM2/content/pixel.png\n"
    session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), "undone")
    assert copied.read_bytes() == (course / "src/CM1/content/pixel.png").read_bytes()
    session.call("undo", "true")
    session.wait(lambda s: "## Alpha" in other.read_text() and copied.is_file(), "redone")
    session.call("undo", "false")
    session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), "undone again")

    # A different picture under that name: nothing is written before the author has chosen.
    copied.parent.mkdir(exist_ok=True)
    copied.write_bytes(b"another picture")
    choose(session, fr.relative_to(course).as_posix())
    session.wait(lambda s: s["doc"] == str(fr), "back to the French one")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "the slide with the picture")
    move = json.dumps({"dstDoc": str(other), "target": "doc", "where": "after"})
    session.call("operate", "move", move)
    session.accepted("click", "Cancel")
    session.wait(lambda s: "Nothing was changed" in s["notice"], "given up")
    assert all(path.read_text() == text for path, text in original.items())
    assert copied.read_bytes() == b"another picture" and not copied.with_name("pixel-2.png").exists()
    session.call("operate", "move", move)
    session.accepted("click", "Keep both")
    session.wait(lambda s: "content/pixel-2.png" in other.read_text(), "both kept")
    assert copied.read_bytes() == b"another picture"
    assert copied.with_name("pixel-2.png").read_bytes() == (course / "src/CM1/content/pixel.png").read_bytes()
    assert "  - src/CM2/content/pixel-2.png\n" in (course / "_quarto.yml").read_text()
    session.wait(lambda s: s["render"] == "ok" and s["thumbs"] >= 3, "render with both", 60)
    session.call("undo", "false")
    original[course / "_quarto.yml"] += "  - src/CM2/content/pixel-2.png\n"
    session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), "undone")
    assert copied.with_name("pixel-2.png").read_bytes() == (course / "src/CM1/content/pixel.png").read_bytes()
    assert copied.read_bytes() == b"another picture"
    copied.unlink()

    # Overview: one column each, and a drag between two of them.
    assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
    session.call("mode", "sheet")
    session.until(lambda: len(json.loads(session.call("columns"))["views"]) == 3, "columns", 20)
    board = json.loads(session.call("columns"))["views"]
    assert [(item["heading"], item["detail"]) for item in board] == [
        ("Lecture one", "src/CM1/en.qmd"), ("Cours un", "src/CM1/fr.qmd"), ("Cours un", "src/CM2/fr.qmd")], board
    session.call("pointerDrag", "src/CM1/en.qmd", "Gamma", "src/CM2/fr.qmd", "Delta", 0.25)
    session.wait(lambda s: "## Gamma" in other.read_text() and "## Gamma" not in en.read_text(), "dragged")
    session.call("undo", "false")
    session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), "undone")


def discovery_scenario(session):
    """Presentations created, renamed and removed under an open window; and from Overview to a slide."""
    course = session.course
    cm = course / "CM"
    slides = lambda count: "---\nformat: revealjs\n---\n" + "".join(f"\n## Slide {n:02}\n\ntext\n"
                                                                   for n in range(count))

    def view():
        return json.loads(session.call("presentations"))

    def editor():
        return json.loads(session.call("workState"))

    def columns():
        return json.loads(session.call("columns"))

    def column(path):
        return next((item for item in columns()["views"] if item["detail"] == path), None)

    def listed(*paths, what=""):
        session.until(lambda: view()["paths"] == list(paths), what or paths, 20, view)

    def write(path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    first, second = "CM/CM1/index.qmd", "CM/CM2/index.qmd"
    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["render"] == "ok", "course open")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "a slide")
    original = session.first.read_text()

    def kept(doc, slide, what):
        state = session.state()
        assert state["doc"] == str(doc) and state["editor"].startswith("## " + slide), (what, state["doc"],
                                                                                       state["editor"])

    # A new presentation in a new folder is listed at once; what is not one never is.
    write(cm / "CM3/index.qmd", slides(3))
    listed(first, second, "CM/CM3/index.qmd", what="created")
    kept(session.first, "Alpha", "a creation")
    book = cm / "Book"
    write(book / "_quarto.yml", "format: revealjs\n")
    write(book / "a.qmd", "## Sigma\n\n{{< include parts/one.qmd >}}\n")
    write(book / "parts/one.qmd", "## One\n\n{{< include two.qmd >}}\n")
    write(book / "parts/two.qmd", "## Two\n")
    write(book / "README.qmd", "## About\n\n```\n{{{< include x.qmd >}}}\n```\n")
    write(book / "docs/notes.qmd", "## Notes\n")
    write(book / "docs/talk.qmd", "---\nformat: revealjs\n---\n\n## Said\n")
    every = ["CM/Book/a.qmd", "CM/Book/docs/talk.qmd", first, second, "CM/CM3/index.qmd"]
    listed(*every, what="only the decks of a new project")
    # The render list of the project is followed as it changes.
    write(book / "_quarto.yml", "project:\n  render: [a.qmd]\nformat: revealjs\n")
    listed("CM/Book/a.qmd", first, second, "CM/CM3/index.qmd", what="render list")
    write(book / "_quarto.yml", "format: html\n")
    listed("CM/Book/docs/talk.qmd", first, second, "CM/CM3/index.qmd", what="another format")
    shutil.rmtree(book)
    listed(first, second, "CM/CM3/index.qmd", what="a folder removed")
    kept(session.first, "Alpha", "changes elsewhere")

    # A save that replaces the file is no removal.
    beside = session.second.with_name("index.qmd~")
    session.second.rename(beside)
    write(session.second, beside.read_text())
    beside.unlink()
    session.quiet(1)
    listed(first, second, "CM/CM3/index.qmd", what="replaced")

    # Another presentation renamed: it is found where it was left, under its new name.
    choose(session, "CM3")
    session.wait(lambda s: s["editor"].startswith("## Slide 00"), "the third")
    session.call("select", "Slide 01", "single")
    session.wait(lambda s: s["editor"].startswith("## Slide 01"), "left on its second slide")
    choose(session, "CM1")
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "back")
    (cm / "CM3").rename(cm / "CM4")
    listed(first, second, "CM/CM4/index.qmd", what="renamed elsewhere")
    kept(session.first, "Alpha", "a rename elsewhere")
    choose(session, "CM4")
    session.wait(lambda s: s["editor"].startswith("## Slide 01"), "its slide kept")
    shutil.rmtree(cm / "CM4")
    listed(first, second, what="removed")
    session.wait(lambda s: s["doc"] == str(session.second) and s["editor"].startswith("## Delta")
                 and "Removed: CM/CM4/index.qmd" in s["notice"], "the neighbour takes its place")
    choose(session, "CM1")
    session.wait(lambda s: s["doc"] == str(session.first) and s["editor"], "the first")

    # The active one renamed, with its folder: the same slide and history.
    session.call("select", "Alpha", "single")
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "a slide")
    session.call("type", "typed ")
    session.wait(lambda s: not s["dirty"] and not s["inFlight"] and "typed ## Alpha" in session.first.read_text(), "saved")
    assert session.call("click", "Fold all").strip() == "true"
    session.wait(lambda s: "Welcome" not in titles(s), "folded")
    moved = cm / "CM9/index.qmd"
    session.first.parent.rename(moved.parent)
    listed(second, "CM/CM9/index.qmd", what="the active one renamed")
    session.wait(lambda s: s["doc"] == str(moved) and "typed ## Alpha" in s["editor"] and s["render"] == "ok",
                 "followed", 60)
    assert view()["name"] == "CM9", view()
    assert "Welcome" not in titles(session.state()), "folded still"
    assert session.call("click", "Unfold all").strip() == "true"
    session.call("undo", "false")
    session.wait(lambda s: moved.read_text() == original, "undo after the rename")

    # Renamed while typing is unsaved: it goes to the new name.
    session.wait(lambda s: s["editor"].startswith("## Alpha"), "shown")
    session.call("type", "late ")
    session.first.parent.mkdir()
    moved.rename(session.first)
    moved.parent.rename(cm / "old")
    session.wait(lambda s: s["doc"] == str(session.first) and not s["dirty"] and not s["inFlight"]
                 and "late ## Alpha" in session.first.read_text(), "typing follows")
    assert not moved.exists() and editor()["gone"] is None, editor()
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == original and s["editor"].startswith("## Alpha"), "undone")

    # Removed while typing is unsaved: nothing is lost, and the file can be written again.
    session.call("type", "kept ")
    session.first.unlink()
    session.until(lambda: editor()["gone"], "held")
    state = session.state()
    assert state["doc"] == str(session.first) and "kept ## Alpha" in state["editor"], state["editor"]
    copy = Path(editor()["gone"])
    assert copy.read_text() == original.replace("## Alpha", "kept ## Alpha"), copy.read_text()
    session.call("type", "more ")
    session.until(lambda: any("more " in item.read_text() for item in copy.parent.iterdir()), "copy follows")
    choose(session, "CM2")
    session.quiet(0.5)
    assert session.state()["doc"] == str(session.first), "left while its typing is nowhere"
    assert not session.first.exists()
    assert session.call("click", "Write the file again").strip() == "true"
    session.wait(lambda s: session.first.is_file() and "more " in session.first.read_text()
                 and "kept " in session.first.read_text() and not s["dirty"] and editor()["gone"] is None, "written")
    listed(first, second, what="back")

    # Or given up, the copy remaining.
    session.wait(lambda s: s["render"] == "ok", "rendered")
    text = session.first.read_text()
    session.call("select", "Gamma", "single")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "a slide")
    session.call("type", "lost ")
    session.first.unlink()
    session.until(lambda: editor()["gone"], "held")
    assert session.call("click", "Close without it").strip() == "true"
    session.wait(lambda s: s["doc"] == str(session.second) and s["editor"].startswith("## Delta"), "closed")
    listed(second, what="gone")
    assert not session.first.exists() and editor()["gone"] is None
    write(session.first, original)
    listed(first, second, what="restored outside")

    # The open document stays while it is no presentation for a while, and goes once left.
    choose(session, "CM1")
    session.wait(lambda s: s["doc"] == str(session.first) and s["editor"], "the first")
    write(session.first, original.replace("format: revealjs", "format: html"))
    session.wait(lambda s: "no longer renders" in s["notice"], "said")
    assert view()["paths"] == [first, second] and session.state()["doc"] == str(session.first), view()
    choose(session, "CM2")
    listed(second, what="left")
    write(session.first, original)
    listed(first, second, what="a presentation again")

    # Overview: columns follow, each keeping its place.
    write(cm / "CM3/index.qmd", slides(40))
    write(cm / "CM4/index.qmd", slides(2))
    write(cm / "CM5/index.qmd", slides(2))
    paths = [first, second, "CM/CM3/index.qmd", "CM/CM4/index.qmd", "CM/CM5/index.qmd"]
    listed(*paths, what="five")
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    session.call("mode", "sheet")
    session.until(lambda: len(columns()["views"]) == 5, "five columns")
    session.call("resize", 1200)          # less than the five columns take
    session.until(lambda: json.loads(session.call("widths"))["window"] == 1200, "resized", 10)
    session.settle()
    session.call("wheel", "CM3", 0, -600)
    session.call("wheel", "CM2", -300, 0)
    session.until(lambda: column("CM/CM3/index.qmd")["y"] > 0 and columns()["board"] > 0, "scrolled")
    before = session.stable(columns)
    scrolled = next(item for item in before["views"] if item["detail"] == "CM/CM3/index.qmd")
    width = before["views"][1]["x"]
    left = before["views"][int(before["board"] // width)]["detail"]
    write(cm / "CM0/index.qmd", slides(1))
    listed("CM/CM0/index.qmd", *paths, what="one more before")
    session.until(lambda: len(columns()["views"]) == 6, "six columns")
    session.until(lambda: [item[0] for item in json.loads(session.call("project"))]
                  == ["CM0", "CM1", "CM2", "CM3", "CM4", "CM5"], "presentation selector", 10)
    after = session.stable(columns)
    assert column("CM/CM3/index.qmd")["y"] == scrolled["y"], after
    now = after["views"][int(after["board"] // after["views"][1]["x"])]["detail"]
    assert now == left, (left, now, after["board"])
    (cm / "CM3").rename(cm / "CM6")
    listed("CM/CM0/index.qmd", first, second, "CM/CM4/index.qmd", "CM/CM5/index.qmd", "CM/CM6/index.qmd",
           what="renamed in Overview")
    session.until(lambda: column("CM/CM6/index.qmd") is not None, "its column")
    session.stable(columns)
    assert column("CM/CM6/index.qmd")["y"] == scrolled["y"], columns()

    # A double click opens the editor on that slide, from any column; Overview is found as it was.
    for path, slide in ((first, "Gamma"), (second, "Delta"), (second, "Delta")):
        session.stable(columns)
        session.call("doubleRow", path, slide)
        session.wait(lambda s: s["doc"] == str(course / path) and s["editor"].startswith("## " + slide)
                     and not editor()["overview"], f"{slide} in the editor")
        state = editor()
        assert state["focused"] and not state["renaming"], state
        assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
        session.settle()
        kept_columns = session.stable(columns)
        assert session.call("click", "Editor").strip() == "true"
        session.settle()
        assert session.call("click", "Overview (Ctrl+Shift+O)").strip() == "true"
        session.settle()
        assert session.stable(columns) == kept_columns, (kept_columns, columns())

    # A folder that holds no presentation yet takes up the first one written in it.
    session.call("set", "overview", "false")
    empty = session.directory / "courses/Empty"
    empty.mkdir()
    session.call("openFolder", empty)
    session.wait(lambda s: s["course"] == str(empty) and not s["doc"], "empty folder")
    write(empty / "talk.qmd", slides(2))
    session.wait(lambda s: s["doc"] == str(empty / "talk.qmd") and s["editor"].startswith("## Slide 00")
                 and s["render"] == "ok", "first presentation", 60)


# --- Overview modes ------------------------------------------------------------------------------

MODES = ("timeline", "sheet")

SECTIONS = """---
format: revealjs
---

# Part one

## One a

## One b

# Part two

## Two a
"""
LOOSE = "---\nformat: revealjs\n---\n\n## L1\n\n## L2\n\n## L3\n"


def memory(session):
    """{process kind: (processes, proportional set size in MB)} of the window and all it started."""
    parents = {}
    for entry in Path("/proc").iterdir():
        if entry.name.isdigit():
            try:
                parents[int(entry.name)] = int((entry / "stat").read_text().rsplit(")", 1)[1].split()[1])
            except (OSError, ValueError):
                pass
    family = {session.process.pid}
    while True:
        more = {pid for pid, parent in parents.items() if parent in family} - family
        if not more:
            break
        family |= more
    result = {}
    for pid in family | set(session.leftovers()):
        try:
            line = Path(f"/proc/{pid}/cmdline").read_bytes()
            size = int(re.search(r"(?m)^Pss:\s+(\d+)", Path(f"/proc/{pid}/smaps_rollup").read_text())[1])
        except (OSError, TypeError):
            continue
        kind = "chromium" if b"chrom" in line else "backend" if b"backend.py" in line \
            else "window" if pid == session.process.pid else "other"
        count, total = result.get(kind, (0, 0))
        result[kind] = (count + 1, total + size / 1024)
    return {kind: (count, round(total)) for kind, (count, total) in sorted(result.items())}


def cached(session):
    files = list((session.directory / "xdg/cache/quarto-workbench/thumbs").glob("*.*"))
    return len(files), sum(item.stat().st_size for item in files)


def overview(session):
    return json.loads(session.call("overviewRows"))


def pictured(session, what="pictures of the rows on screen", timeout=90):
    """Once every row on screen has its picture."""
    def ready():
        found = json.loads(session.call("pictures"))
        return found if found["rows"] and found["ready"] == found["rows"] else None
    return session.until(ready, what, timeout, lambda: [
        json.loads(session.call("pictures")).get("missing"), json.loads(session.call("pictures"))["rows"]])


def measure_modes(session, label):
    """Time the interface is held by each change of mode, and the whole request."""
    before = overview(session)["mode"]
    times = []
    for mode in MODES[::-1] * 2:
        start = time.monotonic()
        held = float(session.call("timedMode", mode))
        times.append(f"{mode} {held:.0f}/{(time.monotonic() - start) * 1000:.0f}")
        session.settle()
    session.call("mode", before)
    print(f"{label}: mode switch ms (rebuild/laid out): {', '.join(times)}", flush=True)


def build_wheel_input(directory):
    """Build the test-only injector for packets QtTest cannot emit."""
    module = directory / "qml/QwbWheelTest"
    module.mkdir(parents=True)
    (module / "qmldir").write_text("module QwbWheelTest\nplugin wheelinput\n")
    source = Path(__file__).with_name("wheel_input.cpp")
    subprocess.run(["/usr/lib/qt6/moc", source, "-o", module / "wheel_input.moc"], check=True)
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "Qt6Quick", "Qt6Qml"], text=True).split()
    subprocess.run(["c++", "-std=c++17", "-shared", "-fPIC", "-I", module,
                    source, "-o", module / "libwheelinput.so", *flags], check=True)
    return module.parent


def wheel_navigation_scenario(session):
    """Count every wheel step on plain slides, fragments and a fitted Timeline."""
    plain = [f"Slide {number:02}" for number in range(21)]
    session.first.write_text("---\nformat: revealjs\n---\n" +
                             "".join(f"\n## {title}\n\nText\n" for title in plain) +
                             "\n## Fragments\n\n[First]{.fragment}\n\n[Second]{.fragment}\n\n## Last\n")
    session.second.write_text("---\nformat: revealjs\n---\n\n## Other A\n\n## Other B\n")
    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["render"] == "ok" and s["editor"].startswith("## Slide 00"), "deck ready")

    def sequence(surface, deltas, expected, spacing=0):
        actual = json.loads(session.call("wheelSequence", surface, json.dumps(deltas), spacing))
        wanted = [[item, -1] if isinstance(item, str) else list(item) for item in expected]
        assert len(actual) == len(wanted), (surface, actual)
        for index, (seen, goal) in enumerate(zip(actual, wanted)):
            assert seen == goal, (surface, index, deltas[index], seen, goal)

    def native(surface, pixel, angle, phase="NoScrollPhase", modifiers=0):
        return json.loads(session.call("nativeWheel", surface, pixel, angle, phase, modifiers))

    def assert_isolated_detents(surface):
        states = []
        for index in range(5):
            if index:
                session.quiet(0.22)  # Separate inputs beyond the unphased gesture idle interval.
            states.append(native(surface, -15, -120))
        lines = (session.directory / "quickshell.log").read_text().splitlines()
        trace = [json.loads(line.split("qwb-wheel ", 1)[1]) for line in lines if "qwb-wheel {" in line][-5:]
        assert len(trace) == 5, trace
        for index, event in enumerate(trace):
            fields = ("surface", "device", "phase", "modifiers", "angle", "pixel",
                      "mode", "steps", "moved", "remainder", "accepted")
            expected = (surface, 4, 0, 0, [0, -120], [0, -15], "wheel", 1, True, 0, True)
            assert tuple(event[field] for field in fields) == expected, (index, event)
            assert states[index]["slide"] == plain[index + 1], (index, states[index])

    assert_isolated_detents("preview")
    sequence("preview", [120] * 5, plain[4::-1])

    # The same Qt device type still uses pixels for phased gestures.
    native("preview", 0, 0, "ScrollBegin")
    assert native("preview", -24, -120, "ScrollUpdate")["slide"] == plain[0]
    assert native("preview", -24, -120, "ScrollUpdate")["slide"] == plain[1]
    assert native("preview", -96, -120, "ScrollMomentum")["slide"] == plain[1]
    native("preview", 0, 0, "ScrollEnd")
    sequence("preview", [120], [plain[0]])

    sequence("preview", [-120] * 20, plain[1:])
    sequence("preview", [120] * 20, plain[-2::-1], spacing=110)
    sequence("preview", [-120, 120] * 10, [plain[1], plain[0]] * 10)
    session.call("previewWheel", 120, -120, 1, 0)
    sequence("preview", [0, 120], [plain[1], plain[0]])
    sequence("preview", [-40, 0, -40, 0, -40], [plain[0]] * 4 + [plain[1]], spacing=110)
    sequence("preview", [-80, 120, -120], [plain[1], plain[0], plain[1]])
    sequence("preview", [-120, -40, 0, -40, -40], [plain[2]] * 4 + [plain[3]], spacing=110)

    def packets(surface, start, packets, device):
        for angle, pixel, offset, remainder in packets:
            state = json.loads(session.call("wheelPacket", surface, 0, pixel, angle, 0, device))
            assert state == [plain[start + offset], remainder], (surface, angle, pixel, state)

    def high_resolution(surface, start, device):
        # The recorded Qt sequence completes one notch and leaves no residue.
        packets(surface, start, [(-64, -15, 0, -64), (-24, 0, 0, -88),
                                 (-16, 0, 0, -104), (-16, 0, 1, 0)], device)
        # Packets carry excess across several uneven thresholds. Reversal clears the residue.
        packets(surface, start + 1, [(-80, -20, 0, -80), (-39, 0, 0, -119),
                                     (-6, 0, 1, -5), (-110, -15, 1, -115),
                                     (-60, 0, 2, -55), (-64, -5, 2, -119),
                                     (-2, 0, 3, -1), (64, 15, 3, 64),
                                     (56, 0, 2, 0), (360, 0, -1, 0)], device)

    high_resolution("preview", 3, "")
    high_resolution("preview", 3, "Mouse")
    high_resolution("preview", 3, "TouchPad")
    sequence("preview", [-120, -120], [plain[4], plain[5]])

    # A partial packet cannot fire later or complete on the next presentation.
    sequence("preview", [-80], [plain[5]])
    choose(session, "CM2")
    session.wait(lambda s: s["render"] == "ok" and s["editor"].startswith("## Other A"), "other deck ready")
    sequence("preview", [0, 0, -40, -80], ["Other A"] * 3 + ["Other B"], spacing=110)

    choose(session, "CM1")
    session.wait(lambda s: s["editor"].startswith("## Slide 05"), "return to the first deck")
    session.call("select", plain[0], "single")
    session.call("set", "overview", "true")
    session.call("mode", "timeline")
    session.until(lambda: json.loads(session.call("timelineState")), "Timeline visible")
    session.accepted("click", "Fit planned timeline")
    fit = json.loads(session.call("timelineState"))
    lane = fit["width"] - fit["headerWidth"]
    assert abs(fit["content"] - lane) < 1e-6 and fit["contentHeight"] - fit["bodyHeight"] < 1e-6, "Fit"
    # Add a positive round-off sized overflow. It must keep the navigation route.
    session.call("set", "timelineZoom", repr(fit["unit"] * (1 + 1e-12)))
    rounded = json.loads(session.call("timelineState"))
    assert 0 < rounded["content"] - lane < 1e-6, "round-off-sized overflow"
    assert_isolated_detents("timeline")
    sequence("timeline", [120] * 5, plain[4::-1])
    sequence("timeline", [-120] * 20, plain[1:])
    sequence("timeline", [-120] * 4 + [120] * 4,
             [("Fragments", 0), ("Fragments", 1), ("Fragments", 2), "Last",
              "Fragments", ("Fragments", 1), ("Fragments", 0), plain[20]])
    sequence("timeline", [120] * 20, plain[-2::-1])
    sequence("timeline", [-120, 120] * 10, [plain[1], plain[0]] * 10)

    high_resolution("fitted", 0, "Unknown")
    session.call("set", "timelineZoom", "100")
    scrolled = json.loads(session.call("wheelPacket", "timeline", -40, 0, 0, 0, "Mouse"))
    assert scrolled["x"] == 40, scrolled
    mixed = json.loads(session.call("wheelPacket", "timeline", 0, -15, -64, 0, "Unknown"))
    assert abs(mixed["x"] - scrolled["x"] - 41.6) < 1e-6, mixed
    zoomed = json.loads(session.call("wheelPacket", "timeline", 0, 78, 0, CTRL, "Mouse"))
    assert abs(zoomed["unit"] - 120) < 1e-6 and zoomed["x"] > mixed["x"], zoomed
    zoomed = native("timeline", 10, 120, modifiers=CTRL)
    assert abs(zoomed["unit"] - 144) < 1e-6, zoomed

    session.call("mode", "sheet")
    session.until(lambda: overview(session)["mode"] == "sheet", "Contact Sheet")
    start = native("sheet", 0, 0)
    after = native("sheet", -15, -120)
    assert abs(after["scroll"] - start["scroll"] - 78) < 1e-6, (start, after)

    session.call("set", "overview", "false")
    session.call("treeScroll", -10000)
    pixels = json.loads(session.call("wheelPacket", "tree", 0, -48, 0, 0, "Mouse"))
    assert pixels["after"] - pixels["before"] == 48, pixels
    mixed = json.loads(session.call("wheelPacket", "tree", 0, -15, -64, 0, "Unknown"))
    assert abs(mixed["after"] - mixed["before"] - 41.6) < 1e-6, mixed
    after = native("tree", -15, -120)
    assert abs(after["scroll"] - mixed["after"] - 78) < 1e-6, after


def timeline_wheel_scenario(session):
    """Clicks pass through Timeline tooltips and wheel input reaches content and scrollbars."""
    session.second.write_text(session.second.read_text() +
                              "".join(f"\n## Extra {n}\n" for n in range(24)))
    session.wait(lambda s: True, "window")
    opened(session)
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    session.call("set", "timelineZoom", "100")
    session.until(lambda: json.loads(session.call("timelineState")), "Timeline")
    session.call("pressRow", "CM2", "Delta", "false")
    click = json.loads(session.call("timelinePointerAt", "slide", 0, "true"))
    assert click["hint"] and click["overTooltip"] and not click["previouslySelected"] and click["selected"], click

    for region, title in (("slide", "Welcome"), ("block", "Intro"), ("empty", ""),
                          ("scrollbar", ""), ("ruler", "")):
        session.call("set", "timelineZoom", "100")
        session.call("scrollBoard", 0, 0)
        state = json.loads(session.call("timelinePointerAt", region, CTRL, "false"))
        if region in ("slide", "block"):
            assert state["row"] == title and state["hint"] and state["overTooltip"], (region, state)
        elif region == "empty":
            assert state["row"] == title, (region, state)
        elif region == "scrollbar":
            assert state["barShown"], state
        assert abs(state["after"] - state["before"] * 1.2) < 0.001, (region, state)

    ordinary = json.loads(session.call("timelinePointerAt", "slide", 0, "false"))
    assert ordinary["before"] == ordinary["after"], ordinary
    sideways = json.loads(session.call("timelinePointerAt", "slide", 0x02000000, "false"))
    assert sideways["before"] == sideways["after"] and sideways["afterScroll"] > sideways["scroll"], sideways


def modes_scenario(session):
    """Timeline and Contact Sheet: alignment and scale, the shared selection and preview, zoom, block
    descriptions, operations across tracks, the displayed presentations and persistence."""
    for name, text in (("CM3", SECTIONS + '\n## Two b {visibility="hidden"}\n\n## Check\n\n'
                        '::: {.quiz}\n\n- a\n- [b]{.correct .fragment}\n\n:::\n'),
                       ("CM4", "---\nformat: revealjs\n---\n" + "".join(f"\n## L{n}\n" for n in range(1, 41)))):
        lecture = session.course / "CM" / name
        lecture.mkdir()
        (lecture / "index.qmd").write_text(text)
    third, long = session.course / "CM/CM3/index.qmd", session.course / "CM/CM4/index.qmd"
    (session.course / "_quarto.yml").write_text('project:\n  title: "Big Data"\n')
    for path, name in ((session.second, "CM2"), (third, "CM3"), (long, "CM4")):
        path.write_text(path.read_text().replace("format: revealjs\n",
                                                 f'pagetitle: "{name} - Big Data"\nformat: revealjs\n'))
    original = {path: path.read_text() for path in (session.first, session.second, third, long)}
    session.wait(lambda s: True, "window")
    opened(session)
    def layout():
        return session.state()["layout"]

    def exercise_panel(name, label):
        def read():
            return json.loads(session.call("panelMotion", name))

        start = read()
        session.accepted("click", label)
        mid = session.until(lambda: (state if 0 < (state := read())["progress"] < 1 else None),
                            f"{label} mid-close", 3, read)
        assert mid["moving"] and 0 < mid["revealed"] < start["revealed"], mid
        assert mid["preview"] > start["preview"], (start, mid)
        session.accepted("click", label)
        restored = session.until(lambda: (state if (state := read())["progress"] == 1 else None),
                                 f"{label} reversed and open", 3, read)
        assert restored == start, (start, restored)

        session.accepted("click", label)
        closed = session.until(lambda: (state if (state := read())["progress"] == 0 else None),
                               f"{label} closed", 3, read)
        assert closed["revealed"] == 0 and closed["preview"] > mid["preview"], closed
        session.accepted("click", label)
        opening = session.until(lambda: (state if 0 < (state := read())["progress"] < 1 else None),
                                f"{label} mid-open", 3, read)
        session.accepted("click", label)
        session.until(lambda: read() == closed, f"{label} reversed and closed", 3, read)
        session.accepted("click", label)
        session.until(lambda: read() == start, f"{label} width restored", 3, read)
        if label == "Assistant":
            assert {(state["boardX"], state["board"]) for state in (start, mid, restored, closed, opening)} == {
                (start["boardX"], start["board"])}, (start, mid, closed, opening)
        assert session.call("same").strip() == "true", label

    session.call("newAssistant")
    session.call("compose", "Draft retained across views")
    session.call("newTerminal")
    editor_layout = session.stable(layout)
    session.call("mark")
    exercise_panel("structureSplitter", "Structure")
    exercise_panel("toolsSplitter", "Tools")
    assert session.stable(layout) == editor_layout
    editor_dock = session.state()["dock"]
    assert editor_dock["kind"] == "terminal" and editor_dock["pid"], editor_dock
    session.call("set", "overview", "true")
    initial = session.stable(layout)
    for mode in ("timeline", "sheet"):
        session.call("mode", mode)
        current = session.stable(layout)
        assert current == initial, (mode, current, initial)
        assert current["resources"] == 0 and current["dockWidth"] > 200, current
        assert current["dockAt"][1] == current["previewAt"][1], current
        assert current["dockHeight"] == current["preview"], current
        assert current["dockAt"][1] + current["dockHeight"] < current["overviewAt"][1], current
        assert current["overview"] > current["previewWidth"] + current["dockWidth"], current
        assert current["overview"] == json.loads(session.call("widths"))["window"] - 8, current
        surfaces = json.loads(session.call("surfaceHierarchy"))
        assert surfaces["tools"] == "#0c0c0c" and surfaces["work"] == "#141516", surfaces
    session.call("dragSplitter", "overviewAssistantSplitter", -60, 0)
    session.call("dragSplitter", "workSplitter", 0, 40)
    resized = session.stable(layout)
    assert abs(resized["dockWidth"] - initial["dockWidth"] - 60) <= 2, resized
    assert abs(resized["preview"] - initial["preview"] - 40) <= 2, resized
    exercise_panel("overviewAssistantSplitter", "Assistant")
    session.accepted("click", "Hide Assistant (Ctrl+`)")
    session.settle()
    hidden = layout()
    assert hidden["dockWidth"] == 0 and hidden["previewWidth"] == hidden["overview"], hidden
    assert hidden["preview"] == resized["preview"], hidden
    session.call("set", "overview", "false")
    assert session.stable(layout) == editor_layout
    kept = session.state()["dock"]
    assert (kept["kind"], kept["pid"], kept["assistant"], kept["draft"]) == (
        "terminal", editor_dock["pid"], editor_dock["assistant"], "Draft retained across views"), kept
    session.call("set", "overview", "true")
    assert session.stable(layout) == hidden
    session.accepted("click", "Assistant")
    session.settle()
    assert layout() == resized
    session.accepted("click", "Assistant")
    session.call("mode", "timeline")
    session.call("set", "overviewShare", "0")
    session.call("set", "toolsOpen", "false")

    def unchanged(what):
        session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), what)

    def line():
        return json.loads(session.call("timelineState"))

    def preview():
        return json.loads(session.call("previewState"))

    def view():
        return overview(session)

    def until(read, condition, what):
        return session.until(lambda: (lambda now: now if condition(now) else None)(read()), what, 30, read)

    # The project by the title of its configuration, a presentation by its page title without it.
    session.call("set", "overview", "true")
    session.call("choosePresentation", "CM/CM2/index.qmd")
    session.call("click", "Presentation")
    session.call("choosePresentation", "CM/CM2/index.qmd")
    session.wait(lambda s: s["doc"] == str(session.second), "second presentation")
    bar = session.until(lambda: (lambda b: b if b["presentation"] == "CM2" else None)(
        json.loads(session.call("topBar"))), "names in the bar", 10, lambda: session.call("topBar"))
    assert bar["project"] == "Big Data", bar
    assert bar["order"][0] < bar["order"][1] and bar["modes"][0] < bar["modes"][1], bar

    # The selectors have no background at rest, one while their menu is open.
    def fills():
        return json.loads(session.call("topBar"))["fills"]

    session.call("hover", "modeSwitch")
    session.until(lambda: fills() == [0, 0], "transparent selectors", 10, fills)
    session.call("click", "Presentation")
    session.until(lambda: fills()[1] > 0, "open menu told", 10, fills)
    # Titles that differ say it all: nothing is repeated beside them.
    session.until(lambda: json.loads(session.call("presentationHints")) == [""] * 4, "no hint beside the titles",
                  10, lambda: session.call("presentationHints"))
    session.accepted("click", "Presentation")
    session.call("hover", "modeSwitch")
    session.until(lambda: fills() == [0, 0], "menu closed by its button", 10, fills)
    session.accepted("click", "Presentation")
    session.until(lambda: fills()[1] > 0, "menu reopened", 10, fills)
    session.call("key", 0x01000000)     # Qt.Key_Escape
    session.call("hover", "modeSwitch")
    session.until(lambda: fills() == [0, 0], "transparent again", 10, fills)

    switch = json.loads(session.call("overviewHeader"))
    assert switch["segments"] == sorted(switch["segments"]) and switch["segments"][-1] < switch["title"], switch
    assert switch["segments"][-1] < switch["toolbar"][0] < switch["title"], switch
    assert all(left < right for left, right in zip(switch["toolbar"], switch["toolbar"][1:])), switch
    assert switch["resources"] == "CM2", switch
    assert not json.loads(session.call("widths"))["tree"], "no left column in Overview"

    # Timeline is the default: a track each, starting together, on one scale.
    assert view()["mode"] == "timeline", view()["mode"]
    shown = until(line, lambda t: len(t["tracks"]) == 4 and all(track["cells"] for track in t["tracks"]), "tracks")
    shown = session.stable(line)
    assert [track["title"] for track in shown["tracks"]] == ["CM1", "CM2", "CM3", "CM4"], shown
    assert [track["count"].replace(" source slide", " slide") for track in shown["tracks"]] == [
        "5 slides", "1 slide", "6 slides · 1 hidden · 1 quiz", "40 slides"], shown
    assert [track["active"] for track in shown["tracks"]] == [False, True, False, False], shown
    assert len({track["cells"][0]["x"] for track in shown["tracks"]}) == 1, shown
    assert shown["marks"][0] == ["0:00", shown["headerWidth"]], shown["marks"]
    intro, second = shown["tracks"][0]["blocks"]
    assert (intro["title"], second["title"]) == ("Intro", "Second")
    assert intro["x"] == shown["headerWidth"] + shown["unit"] and second["x"] == intro["x"] + 2 * shown["unit"]
    assert intro["width"] == second["width"] == 2 * shown["unit"]
    welcome = next(cell for cell in shown["tracks"][0]["cells"] if cell["title"] == "Welcome")
    assert not welcome["untimed"] and welcome["pictured"] and welcome["width"] == shown["unit"]
    assert shown["tracks"][0]["total"] == 300 and shown["tracks"][3]["total"] == 2400
    hidden = [cell["title"] for cell in shown["tracks"][2]["cells"] if cell["hidden"]]
    assert hidden == ["Two b"] and [cell["quiz"] for cell in shown["tracks"][2]["cells"]][-1], shown["tracks"][2]
    # Only the slides in sight exist.
    assert len(shown["tracks"][3]["cells"]) < 40, len(shown["tracks"][3]["cells"])
    # A hidden slide is not in the deck: it has no picture.
    until(line, lambda t: all(cell["ready"] for track in t["tracks"] for cell in track["cells"]
                              if cell["pictured"] and cell["x"] < t["width"] and not cell["hidden"]), "pictures of the slides in sight")

    # One selection for the editor, the preview and both modes.
    session.call("pressRow", "CM/CM1/index.qmd", "Gamma", "false")
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "Gamma")
    found = until(preview, lambda p: p["detail"] == "CM1" and p["number"] == "4 / 5" and p["image"], "preview of Gamma")
    assert found["visible"] and found["board"] and found["height"] > 200, found
    selected = view()["selection"]
    for mode in ("sheet", "timeline", "sheet", "timeline"):
        session.call("mode", mode)
        session.settle()
        assert (view()["doc"], view()["selection"]) == (str(session.first), selected), (mode, view())
        assert preview()["slide"] == found["slide"], (mode, preview())
        surfaces = json.loads(session.call("surfaceHierarchy"))
        assert not surfaces["left"] and surfaces["work"] == "#141516", (mode, surfaces)
        assert surfaces["overview"] == ("#101112" if mode == "timeline" else "#141516"), (mode, surfaces)
        assert surfaces["previewInWork"] and surfaces["workspaceInWork"], (mode, surfaces)
    for label in ("Editor", "Overview (Ctrl+Shift+O)"):
        assert session.call("click", label).strip() == "true"
        session.settle()
        state = session.state()
        assert state["selection"] == selected and state["editor"].startswith("## Gamma"), (label, state["editor"])
    assert session.call("click", "Next slide").strip() == "true"
    until(preview, lambda p: p["detail"] == "CM1" and p["number"] == "5 / 5", "next from the preview")
    until(line, lambda t: [c["number"] for c in t["tracks"][0]["cells"] if c["selected"]] == [5], "selected there")
    session.call("focusOverview")
    session.call("key", LEFT)
    session.wait(lambda s: s["editor"].startswith("## Gamma"), "back by the arrow")
    session.call("key", DOWN)
    session.wait(lambda s: s["doc"] == str(session.second), "the track under")
    session.call("key", UP)
    session.wait(lambda s: s["doc"] == str(session.first) and s["editor"].startswith("## Welcome"), "and above")

    # The scale: Ctrl and the wheel about the selected slide, the fit, pictures from a width on.
    session.call("pressRow", "CM/CM4/index.qmd", "L9", "false")
    session.wait(lambda s: s["editor"].startswith("## L9"), "L9")

    before = session.stable(line)
    session.call("timelineWheel", 600, 120, CTRL)
    after = until(line, lambda t: t["unit"] > before["unit"], "zoomed in")
    after = session.stable(line)
    def time_at_pointer(state):
        return (600 + state["scrollX"]) / state["unit"]
    assert abs(time_at_pointer(after) - time_at_pointer(before)) < 0.03
    session.call("set", "timelineZoom", "8")
    low = until(line, lambda t: t["unit"] == 8, "zoomed out")
    low = session.stable(line)
    assert not any(cell["pictured"] and not cell["untimed"] for track in low["tracks"] for cell in track["cells"]), low
    assert len(low["tracks"][3]["cells"]) == 40 and low["tracks"][0]["blocks"], low
    assert [cell["title"] for cell in low["tracks"][3]["cells"] if cell["selected"]] == ["L9"], low
    session.call("click", "Fit planned timeline")
    until(line, lambda t: t["scrollX"] == 0 and t["longest"] * t["unit"] <= t["width"] - t["headerWidth"],
          "planned blocks fit")
    # A sideways scroll moves every track and the ruler, the headers staying.
    session.call("set", "timelineZoom", "64")
    session.call("scrollBoard", 0, 0)
    start = session.stable(line)
    session.call("timelineWheel", 400, -360, 0)
    until(line, lambda t: t["scrollX"] > 0, "plain wheel scrolls an overflowing Timeline")
    assert session.state()["editor"].startswith("## L9"), "an overflowing Timeline scrolls without navigating"
    session.call("scrollBoard", 0, 0)
    session.call("timelineWheel", 400, -360, 0x02000000)    # Shift
    moved = until(line, lambda t: t["scrollX"] > 0, "scrolled along")
    moved = session.stable(line)
    assert [track["header"] for track in moved["tracks"]] == [0] * 4, moved
    for label, x in moved["marks"]:
        minutes, seconds = map(int, label.split(":"))
        assert abs(x - (moved["headerWidth"] - moved["scrollX"] + (minutes + seconds / 60) * 64)) <= 1
    session.call("scrollBoard", 0, 0)

    def drawable_thumbnails():
        found = json.loads(session.call("pictures"))
        # The hidden source slide has no rendered page to capture.
        return found["ready"] and set(found.get("missing", ())) <= {"Two b"}

    session.until(drawable_thumbnails, "visible Timeline pictures before zoom", 30)
    zoomed = json.loads(session.call("timelineThumbnailZoom"))
    assert zoomed["retained"] and not zoomed["requested"], zoomed
    session.until(drawable_thumbnails, "visible Timeline pictures after zoom", 30)

    session.call("set", "timelineZoom", "128")
    session.call("scrollBoard", 0, 0)
    # A description, from the button of its segment: written under the opening comment.
    session.call("describe", "CM/CM1/index.qmd", "Intro")
    session.until(lambda: session.call("writeDescription", "Aim: the words.\nThen an example.").strip() == "true",
                  "dialog", 10)
    written = ("<!-- BLOC -->\n<!-- title: Intro -->\n<!-- description:\nAim: the words.\nThen an example."
               "\n-->\n")
    session.wait(lambda s: written in session.first.read_text(), "description written")
    described = session.first.read_text()
    assert described == original[session.first].replace("<!-- BLOC: Intro -->\n", written), described

    def texts():
        return json.loads(session.call("blockTexts"))

    until(texts, lambda t: any(b["about"].startswith("Aim: the words. Then") for b in t), "on the segment")
    session.wait(lambda s: s["render"] == "ok", "rendered", 60)
    assert not session.state()["problems"], session.state()["problems"]
    session.call("mode", "sheet")
    until(texts, lambda t: any(b["about"].startswith("Aim") for b in t), "under the title in the sheet")
    session.call("doubleDescription", "CM/CM1/index.qmd", "Intro")
    session.until(lambda: session.call("writeDescription", "Aim: the words.\nThen an example.").strip() == "true",
                  "the same dialog from the sheet", 10)
    session.call("mode", "timeline")
    session.call("doubleDescription", "CM/CM1/index.qmd", "Intro")
    session.until(lambda: session.call("writeDescription", "Aim: the words.\nThen an example.").strip() == "true",
                  "the same dialog from a double click on the segment", 10)
    assert session.first.read_text() == described

    # A block is selected in its own right in every view, even when the preview belongs to another deck.
    session.call("pressRow", "CM2", "Delta", "false")
    session.wait(lambda s: s["doc"] == str(session.second), "preview another presentation")
    retained = preview()["slide"]
    assert retained and preview()["detail"] == "CM2"
    for mode in ("timeline", "sheet"):
        session.call("mode", mode)
        session.call("pressRow", "CM1", "Intro", "false")
        session.wait(lambda s: s["selection"] == ["b1"] and s["editor"].startswith("<!-- BLOC -->"),
                     f"only the block selected in {mode}")
        assert preview()["slide"] == retained and preview()["detail"] == "CM2"
    session.call("set", "overview", "false")
    session.call("select", "Beta", "single")
    session.wait(lambda s: s["editor"].startswith("## Beta"), "a slide selected in Structure")
    beta_preview = preview()["slide"]
    assert beta_preview and beta_preview != retained
    session.call("select", "Intro", "single")
    session.wait(lambda s: s["selection"] == ["b1"], "only the block selected in Structure")
    assert preview()["slide"] == beta_preview
    session.call("set", "overview", "true")
    session.call("mode", "timeline")
    chosen = until(line, lambda t: next((b for b in t["tracks"][0]["blocks"] if b["selected"]), None),
                   "block outline shown")
    assert not any(c["selected"] for c in chosen["tracks"][0]["cells"])
    # Selecting a different slide updates the preview; deleting the block removes both its slides.
    session.call("pressRow", "CM1", "Welcome", "false")
    session.wait(lambda s: s["editor"].startswith("## Welcome"), "another slide selected")
    welcome_preview = preview()["slide"]
    assert welcome_preview and welcome_preview != beta_preview
    session.call("pressRow", "CM1", "Intro", "false")
    assert preview()["slide"] == welcome_preview
    session.call("key", DELETE)
    session.wait(lambda s: all(title not in session.first.read_text() for title in ("## Alpha", "## Beta", "title: Intro"))
                 and "## Gamma" in session.first.read_text(), "deletion targets the whole selected block")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == described, "block deletion undone byte for byte")
    # The description goes with its block: moved, and across tracks; undone and redone.
    session.call("pressRow", "CM1", "Intro", "true")
    session.wait(lambda s: s["selection"] == ["b1"], "block selected before moving")
    entries = json.loads(session.call("menuEntries"))
    assert {"Move left", "Move right"} <= set(entries), entries
    session.accepted("pick", "Move right")
    session.wait(lambda s: session.first.read_text().index("BLOC: Second")
                 < session.first.read_text().index("title: Intro"), "moved right")
    assert written in session.first.read_text(), session.first.read_text()
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == described, "moved back")
    session.call("dragHold", "CM/CM1/index.qmd", "Intro", "CM/CM2/index.qmd", "CM/CM2/index.qmd", "0.5")
    drag_appearance(session, "CM/CM1/index.qmd", "Intro")
    session.call("release", 0)
    session.wait(lambda s: written in session.second.read_text() and "title: Intro" not in session.first.read_text(),
                 "block and description on the other track")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == described
                 and session.second.read_text() == original[session.second], "transfer undone")
    session.call("undo", "true")
    session.wait(lambda s: written in session.second.read_text(), "redone")
    session.call("undo", "false")
    session.call("undo", "false")
    unchanged("all undone")
    # A slide reordered on its track, then taken to another one.
    session.call("dragHold", "CM/CM1/index.qmd", "Gamma", "CM/CM1/index.qmd", "Alpha", "0.2")
    track = line()["tracks"][0]
    target = next(cell for cell in track["cells"] if cell["title"] == "Alpha")
    assert not target["border"] and track["insertions"] == [
        {"x": target["x"] - 2, "width": 2, "height": target["height"]}
    ], (target["border"], track["insertions"])
    session.call("release", 0)
    session.wait(lambda s: session.first.read_text().index("## Gamma") < session.first.read_text().index("## Alpha"),
                 "reordered")
    session.call("undo", "false")
    unchanged("reorder undone")
    session.call("pointerDrag", "CM/CM1/index.qmd", "Gamma", "CM/CM3/index.qmd", "One b", "0.2")
    session.wait(lambda s: "## Gamma" in third.read_text() and "## Gamma" not in session.first.read_text(), "across")
    session.call("undo", "false")
    unchanged("slide transfer undone")

    # The preview goes through the title slide of a section: the track shows it selected, and it is
    # not taken for something out of sight.
    session.call("pressRow", "CM/CM3/index.qmd", "One b", "false")
    session.wait(lambda s: s["editor"].startswith("## One b"), "One b")
    assert session.call("click", "Next slide").strip() == "true"
    session.wait(lambda s: s["editor"].startswith("# Part two"), "the title slide of the section")
    until(line, lambda t: [c["title"] for c in t["tracks"][2]["cells"] if c["selected"]] == ["Part two"],
          "shown selected")
    session.call("focusOverview")
    session.call("key", RIGHT)
    session.wait(lambda s: s["editor"].startswith("## Two a"), "and on from it")

    # Several slides gathered, copied to another track and undone; a drop past the end of a track.
    session.call("pressRow", "CM/CM1/index.qmd", "Alpha", "false")
    session.call("pressWith", "CM/CM1/index.qmd", "Gamma", CTRL)
    session.wait(lambda s: len(s["selection"]) == 2, "two gathered")
    session.call("focusOverview")
    session.call("keyWith", ord("C"), CTRL)
    session.wait(lambda s: "Copied" in s["notice"], "copied")
    session.call("pressRow", "CM/CM2/index.qmd", "Delta", "false")
    session.wait(lambda s: s["doc"] == str(session.second), "other track")
    session.call("focusOverview")
    session.call("keyWith", ord("V"), CTRL)
    session.wait(lambda s: all(name in session.second.read_text() for name in ("## Alpha", "## Gamma")), "pasted")
    session.call("undo", "false")
    unchanged("paste undone")
    session.call("dragPast", "CM/CM1/index.qmd", "Alpha", "CM/CM2/index.qmd")
    session.wait(lambda s: "## Alpha" in session.second.read_text()
                 and session.second.read_text().index("## Delta") < session.second.read_text().index("## Alpha"),
                 "appended")
    session.call("undo", "false")
    unchanged("append undone")
    # A drag held at the edge of the tracks goes along them.
    session.call("scrollBoard", 0, 0)
    session.call("dragEdge", "CM/CM4/index.qmd", "L1")
    until(line, lambda t: t["scrollX"] > 200, "scrolled by the drag")
    session.call("key", 0x01000000)     # Qt.Key_Escape
    session.call("release", 0)
    session.quiet(0.5)
    assert all(path.read_text() == text for path, text in original.items())
    session.call("scrollBoard", 0, 0)

    # Which presentations are shown, apart from which one is active.
    def shown_state():
        return json.loads(session.call("shownState"))

    def displayed(count, what):
        until(view, lambda v: len(v["views"]) == 1 or True, what)
        until(line, lambda t: len(t["tracks"]) == count, what)

    session.call("pressRow", "CM/CM4/index.qmd", "L2", "false")
    session.wait(lambda s: s["doc"] == str(long), "long one")
    assert shown_state()["count"] == "4/4", shown_state()
    session.call("toggleDisplayed", "CM4")
    displayed(3, "one left out")
    now = shown_state()
    assert now["count"] == "3/4" and now["entries"][3] == ["CM4", False, True], now
    assert session.state()["doc"] == str(long), "leaving it out keeps it active"
    before = long.read_text()
    session.call("focusOverview")
    session.call("key", DELETE)     # nothing shown of the active one: no key acts on it
    session.quiet(1)
    assert long.read_text() == before, "deleted out of sight"
    session.call("openFilter")
    assert session.call("click", "Show no presentation in Overview").strip() == "true"
    session.call("closeFilter")
    displayed(0, "none")
    assert shown_state()["nothing"] and shown_state()["count"] == "0/4", shown_state()
    session.call("openFilter")
    assert session.call("click", "Show every presentation in Overview").strip() == "true"
    session.call("closeFilter")
    displayed(4, "all")
    session.call("set", "timelineZoom", "24")
    assert session.call("click", "Zoom in").strip() == "true"
    until(line, lambda t: abs(t["unit"] - 28.8) < 0.001, "zoom in button")
    assert session.call("click", "Zoom out").strip() == "true"
    until(line, lambda t: abs(t["unit"] - 24) < 0.001, "zoom out button")
    assert session.call("click", "Fit planned timeline").strip() == "true"
    until(line, lambda t: t["scrollX"] == 0 and t["unit"] != 24, "fit button")
    session.call("toggleDisplayed", "CM2")
    displayed(3, "second left out")
    assert all(path.read_text() == text for path, text in original.items())

    # The Slide header keeps the split in Overview too.
    both = preview()
    session.accepted("click", "Slide")
    session.settle()
    assert preview()["boardHeight"] == both["boardHeight"]
    session.call("maximizePane", "preview")
    until(preview, lambda p: p["maximized"] and not p["board"], "maximised")
    session.call("maximizePane", "preview")
    until(preview, lambda p: p["board"], "given back")
    session.call("dragSplitter", "workSplitter", 0, -80)
    moved = until(preview, lambda p: abs(p["boardHeight"] - both["boardHeight"] - 80) <= 2, "splitter moved")

    # Persisted: the mode and what is shown by project, the splitter and the scale.
    session.call("mode", "sheet")
    session.call("set", "timelineZoom", "90")
    session.persisted()
    session.restart()
    session.wait(lambda s: s["doc"], "restored")
    until(view, lambda v: v["mode"] == "sheet" and len(v["views"]) == 3, "mode and filter kept")
    assert abs(preview()["boardHeight"] - moved["boardHeight"]) <= 2, (preview(), moved)
    assert layout()["dockWidth"] == 0, layout()
    session.accepted("click", "Assistant")
    session.settle()
    assert layout()["dockWidth"] == resized["dockWidth"], layout()
    session.accepted("click", "Assistant")
    session.call("mode", "timeline")
    until(line, lambda t: t["unit"] == 90, "scale kept")
    session.call("mode", "sheet")
    other = session.directory / "courses/Other"
    other.mkdir()
    (other / "deck.qmd").write_text(LOOSE)
    session.call("openFolder", other)
    session.wait(lambda s: s["doc"] == str(other / "deck.qmd"), "other project")
    until(view, lambda v: v["mode"] == "timeline" and len(v["views"]) == 1, "another project has its own")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["doc"].startswith(str(session.course)), "back")
    until(view, lambda v: v["mode"] == "sheet" and len(v["views"]) == 3, "found as left")

    # A mode kept from before these two is read as one of them.
    for old, now in (("thumbnails", "sheet"), ("blocks", "timeline")):
        session.call("set", "modes", json.dumps({str(session.course): old}))
        until(view, lambda v: v["mode"] == now, old)

    # A double click on a slide of a track opens the editor on it.
    session.call("doubleRow", "CM/CM3/index.qmd", "Two a")
    session.wait(lambda s: s["doc"] == str(third) and s["editor"].startswith("## Two a")
                 and not zoomed_overview(session), "slide in the editor")


COUNTED = """---
format: revealjs
---

## Welcome

<!-- BLOC: Intro -->

## Alpha

a

## Beta {visibility="hidden"}

b

<!-- /BLOC -->

## Check

::: {.quiz}

- a
- [b]{.correct .fragment}

:::
"""


GROUPED = """---
title: Deck
format: revealjs
---

## Lead

<!-- BLOC -->
<!-- title: First -->

## A1

## A2

<!-- /BLOC -->

## Between

# Part

<!-- BLOC -->
<!-- title: Second -->

## B1

<!-- /BLOC -->

## Last
"""


def sheet_scenario(session):
    """The Contact Sheet grouped by block and folded there, and the numbers of the source in the tree."""
    deck = session.course / "CM/CM3/index.qmd"
    deck.parent.mkdir()
    deck.write_text(GROUPED)
    session.wait(lambda s: True, "window")
    opened(session)
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    label = "CM/CM3/index.qmd"
    for name in ("CM1", "CM2"):
        session.call("toggleDisplayed", name)

    def press(title):
        session.call("pressRow", label, title, "false")
        session.wait(lambda s: s["doc"] == str(deck), "its presentation")

    # The tree of Editor: each slide beside its picture, the headers of blocks without one.
    session.call("mode", "sheet")
    press("Lead")
    session.call("set", "overview", "false")

    # Numbers below titles, a uniform panel ground, and inset rounded highlights.
    def read():
        return json.loads(session.call("structureLook"))

    session.until(lambda: any(row["title"] == "Lead" and row["number"] == "2" for row in read()),
                  "rendered numbering", 30, read)
    found = {row["title"]: row for row in session.stable(read)}
    assert not {"course", "document"} & {row["kind"] for row in found.values()}, found
    assert found["First"]["depth"] == found["Between"]["depth"] == found["Part"]["depth"] == 0, found
    assert found["A1"]["depth"] == 1 and found["Last"]["depth"] == 0, found
    assert found["Between"]["indent"] < found["A1"]["indent"], found
    for title in ("Lead", "A1", "A2", "Between", "B1", "Last"):
        assert found[title]["height"] > 40, (title, found[title])
    for title in ("First", "Second"):
        assert found[title]["height"] == 26, (title, found[title])
    numbers = [found[title]["number"] for title in ("Lead", "A1", "A2", "Between", "B1", "Last")]
    assert numbers == ["2", "3", "4", "5", "7", "8"], numbers
    # The title slide of a section is a slide, numbered under its title.
    assert (found["Part"]["number"], found["Part"]["beside"]) == ("6", False), found["Part"]
    assert all(row["below"] and row["radius"] > 0 and row["inset"] for row in found.values()), found
    assert all(found[title]["bold"] for title in ("First", "Part", "Second")), found
    assert all(row["ground"] == "#0c0c0c" for row in found.values()), found
    assert {row["selectedFill"] for row in found.values()} - {""} == {"#304650"}, found
    assert [found[title]["joined"] for title in ("Lead", "A1", "A2", "B1", "Last")] \
        == [True, False, False, False, True], found

    # Numbers come from the source, identical and hidden slides each their own, a quiz one, whatever
    # the render does: this deck has none. Only authored titles are written.
    bare = GROUPED + """
## {.center}

made up text

## Same

x

## Same

x

<!--
## Gone
-->

## {visibility="hidden"}

secret

## Check

::: {.quiz}

- a
- [b]{.correct .fragment}

:::

## End

{{< include missing.qmd >}}
"""
    deck.write_text(bare)

    def slides():
        return [(row["label"], row["number"]) for row in json.loads(session.call("structureLook"))
                if row["number"] and row["kind"] in ("title", "section", "slide")]

    def numbered(labels, what, source=True):
        expected = [(label, ("Source " if source else "") + str(number)) for number, label in enumerate(labels, 1)]
        session.until(lambda: slides() == expected, what, 20, slides)

    every = ["Title slide", "Lead", "A1", "A2", "Between", "Part", "B1", "Last", "", "Same", "Same", "Gone",
             "", "Quiz · Check", "End"]
    numbered(every, "numbered from the source")
    assert deck.read_text() == bare
    session.call("select", "Between", "single")
    session.wait(lambda s: s["editor"].startswith("## Between"), "Between")
    session.call("operate", "delete", "{}")
    numbered([label for label in every if label != "Between"], "renumbered at once")
    session.call("undo", "false")
    numbered(every, "and back")
    session.call("set", "overview", "true")
    press("made up text")
    session.call("focusOverview")
    session.call("key", 0x01000031)     # Qt.Key_F2
    session.until(lambda: session.call("accept_field", "Given").strip() == "true", "name field", 10)
    session.wait(lambda s: deck.read_text() != bare, "named")
    session.call("set", "overview", "false")
    numbered(every[:8] + ["Given"] + every[9:], "its title")
    session.call("undo", "false")
    session.wait(lambda s: deck.read_text() == bare, "name undone")
    deck.write_text(GROUPED)
    numbered(every[:8], "as before", source=False)
    session.call("set", "overview", "true")

    def sheet():
        return json.loads(session.call("sheetLayout"))

    def shows(cells, groups, what):
        session.until(lambda: (lambda found: [cell["title"] for cell in found["cells"]] == cells
                               and [(g["title"], g["count"].replace(" source slide", " slide"), g["open"])
                                    for g in found["groups"]] == groups)(sheet()),
                      what, 10, sheet)
        return session.stable(sheet)

    # Thumbnails: each block a grid under its header, every slide once, in source order.
    every = ["Title slide", "Lead", "A1", "A2", "Between", "Part", "B1", "Last"]
    opened_ = [("First", "2 slides", True), ("Second", "1 slide", True)]
    found = shows(every, opened_, "grouped")
    lines = {}
    for cell in found["cells"]:
        lines.setdefault(cell["y"], []).append((cell["title"], cell["banded"]))
    assert list(lines.values()) == [
        [("Title slide", False), ("Lead", False)], [("A1", True), ("A2", True)],
        [("Between", False), ("Part", False)], [("B1", True)], [("Last", False)]], lines

    # A range passing a block on its way does not take the whole of it.
    press("Lead")
    for _ in range(2):
        session.call("keyWith", 0x01000014, 0x02000000)     # Shift+Right
    session.wait(lambda s: len(s["selection"]) == 2, "Lead and A1 alone")

    # A block is closed by its triangle; nothing is done to a selection it hides.
    press("A1")
    session.call("foldGroup", label, "First")
    closed = [("First", "2 slides", False), opened_[1]]
    shows(["Title slide", "Lead", "Between", "Part", "B1", "Last"], closed, "closed")
    session.call("focusOverview")
    session.call("key", 0x01000007)     # Qt.Key_Delete
    shows(every, opened_, "shown before it is acted on")
    session.quiet(1)
    assert deck.read_text() == GROUPED, "deleted out of sight"

    # A slide dropped on a header goes into the block; a closed one stays closed through it.
    session.call("foldGroup", label, "Second")
    one = [opened_[0], ("Second", "1 slide", False)]
    shows(every[:6] + ["Last"], one, "second closed")
    session.call("pointerDrag", label, "Between", label, "First", "0.5")
    session.wait(lambda s: deck.read_text().index("## Between") < deck.read_text().index("<!-- /BLOC -->"),
                 "dropped into the block")
    shows(every[:6] + ["Last"], [("First", "3 slides", True), one[1]], "still closed")
    session.call("undo", "false")
    session.wait(lambda s: deck.read_text() == GROUPED, "undone")

    # Every block at once, by the header button.
    session.call("foldGroup", label, "Second")
    shows(every, opened_, "both open")
    assert session.call("click", "Fold all").strip() == "true"
    shows(["Title slide", "Lead", "Between", "Part", "Last"],
          [("First", "2 slides", False), ("Second", "1 slide", False)], "all folded")
    assert session.call("click", "Unfold all").strip() == "true"
    shows(every, opened_, "all unfolded")

    session.call("set", "overview", "false")
    session.call("editorDragHold", "Lead", "First")
    drag_appearance(session, "", "Lead")
    session.call("keyWith", ESCAPE, 0)
    session.call("release", 0)
    assert json.loads(session.call("dragAppearance", "", "")) is None
    assert deck.read_text() == GROUPED

    # The space below the tree still targets the end of the presentation, outside any block.
    session.call("editorDragHold", "First", "")
    session.call("release", 0)
    session.wait(lambda s: deck.read_text().index("<!-- title: First -->") > deck.read_text().index("## Last"),
                 "root block moved to the end of the presentation")
    session.call("undo", "false")
    session.wait(lambda s: deck.read_text() == GROUPED, "undo restores the exact source")


def numbering_scenario(session):
    """Reveal has 92 pages, while the quiz remains one source unit in each view."""
    course = session.course.parent / "Numbering"
    deck = course / "CM1" / "index.qmd"
    deck.parent.mkdir(parents=True)
    (course / "_quarto.yml").write_text("project:\n  type: default\n  output-dir: dist\n")
    (deck.parent / "quiz.lua").write_text(QUIZ_FILTER)
    prefix, quiz, _ = re.split(r"^## (?:Before|After)$", QUIZ_DECK, flags=re.MULTILINE)
    quiz = quiz[quiz.index("## Which one?"):]
    source = prefix + "".join(f"\n## Page {i}\n\nText\n" for i in range(1, 19))
    source += "\n<!-- BLOC: Quiz block -->\n\n" + quiz + "\n<!-- /BLOC -->\n"
    source += "".join(f"\n## Page {i}\n\nText\n" for i in range(22, 93))
    deck.write_text(source)
    session.wait(lambda s: True, "window")
    session.call("openFolder", course)
    session.wait(lambda s: s["render"] == "ok", "92 pages rendered")
    session.call("set", "toolsOpen", "false")

    def editor_number(name):
        return next((row["number"] for row in json.loads(session.call("structureLook"))
                     if row["title"] == name), "")

    title = "Quiz · Which one?"
    session.call("select", "Page 11", "single")
    session.until(lambda: json.loads(session.call("previewState"))["number"] == "11 / 92", "preview 11 of 92")
    assert json.loads(session.call("previewState"))["detail"] == "CM1"
    session.call("select", title, "single")
    session.until(lambda: editor_number(title) == "19–21", "editor quiz range")
    assert editor_number("Quiz block") == "3 slides"
    assert json.loads(session.call("previewState"))["number"] == "19 / 92"
    for page in (20, 21, 22):
        assert session.call("click", "Next slide").strip() == "true"
        session.until(lambda: json.loads(session.call("previewState"))["number"] == f"{page} / 92",
                      f"preview page {page}")
    session.call("set", "overview", "true")
    session.call("pressRow", "CM1", title, "false")

    def timeline():
        return json.loads(session.call("timelineState"))["tracks"][0]

    track = session.until(lambda: (lambda track: track if any(cell["title"] == title and cell["label"] == "19–21"
                                                             for cell in track["cells"]) else None)(timeline()),
                          "one Timeline cell numbered 19–21")
    assert track["count"] == "92 slides · 1 quiz", track["count"]
    session.call("mode", "sheet")
    session.call("pressRow", "CM1", title, "false")

    def sheet():
        return json.loads(session.call("sheetLayout"))

    session.until(lambda: any(cell["title"] == title and cell["number"] == "19–21"
                              for cell in sheet()["cells"]), "Contact Sheet quiz range")
    assert next(group["count"] for group in sheet()["groups"] if group["title"] == "Quiz block") == "3 slides"
    assert json.loads(session.call("indicators"))["heads"] == ["92 slides"]
    assert json.loads(session.call("shownState"))["count"] == "1/1"
    assert deck.read_text() == source

    deck.write_text(source + "\n{{< include missing.qmd >}}\n")
    session.wait(lambda s: s["render"] == "error", "render failed")
    session.until(lambda: json.loads(session.call("indicators"))["heads"] == ["90 source slides"],
                  "structural fallback after render failure")
    session.call("set", "overview", "false")
    session.call("select", title, "single")
    session.until(lambda: editor_number(title) == "Source 19", "editor source fallback")
    assert json.loads(session.call("previewState"))["number"] == "Source 19 / 90"


def slide_count_label(deck):
    rendered = deck["rendered"]
    count = deck["source"] if rendered is None else rendered
    suffix = " source" if rendered is None else ""
    label = f"{count}{suffix} slide" + ("s" if count != 1 else "")
    return label + (f" · {deck['hidden']} hidden" if deck["hidden"] else "")


def indicators_scenario(session):
    """The counts of Overview: at each level, after edits, undo, outside changes and transfers."""
    third = session.course / "CM/CM3/index.qmd"
    third.parent.mkdir()
    session.first.write_text(COUNTED)
    session.second.write_text("---\nformat: revealjs\n---\n\n# Part\n\n## One\n\n## Two\n")
    third.write_text("---\ntitle: Titled\nformat: revealjs\n---\n\n## Only\n")
    original = {path: path.read_text() for path in (session.first, session.second, third)}
    session.wait(lambda s: True, "window")
    session.call("openFolder", session.course)
    session.wait(lambda s: s["doc"] == str(session.first) and s["render"] == "ok", "first render")
    session.call("set", "overview", "true")

    def shown():
        found = json.loads(session.call("indicators"))
        state = json.loads(session.call("shownState"))
        return dict(found, presentations=state["count"])

    def counted(counts, what, quiz=True):
        def matches(now):
            if [(deck["source"], deck["hidden"]) for deck in now["decks"]] != counts:
                return None
            heads = [slide_count_label(deck) for deck in now["decks"]]
            if quiz:
                heads[0] += " · 1 quiz"
            presentations = f"{len(counts)}/{len(counts)}"
            return now if (now["heads"], now["presentations"]) == (heads, presentations) else None

        return session.until(lambda: matches(shown()), what, 20, shown)

    def unchanged(what):
        session.wait(lambda s: all(path.read_text() == text for path, text in original.items()), what)

    initial = [(3, 1), (3, 0), (2, 0)]
    found = counted(initial, "first counts")
    assert found["kept"] == ["CM1", "CM2", "CM3"], found["kept"]
    assert found["blocks"] == [["Intro", "1 slide · 1 hidden"]], found

    # A structural edit, undone and done again.
    session.call("pressRow", "CM1", "Intro", "false")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro -->"), "block")
    session.call("operate", "hide", "{}")
    hidden = [(2, 2), (3, 0), (2, 0)]
    found = counted(hidden, "block hidden")
    assert found["blocks"][0][1].replace(" source slide", " slide") == "0 slides · 2 hidden", found
    session.call("undo", "false")
    counted(initial, "undone")
    session.call("undo", "true")
    counted(hidden, "redone")
    session.call("undo", "false")
    unchanged("restored")

    # A change made outside.
    session.second.write_text(original[session.second] + "\n## Three\n")
    counted([(3, 1), (4, 0), (2, 0)], "slide added outside")
    session.second.write_text(original[session.second])
    counted(initial, "outside change reverted")

    # A transfer between presentations counts in both, and back.
    session.call("pointerDrag", "CM1", "Intro", "Titled", "Titled", "0.5")
    counted([(2, 0), (3, 0), (3, 1)], "block moved across")
    session.call("undo", "false")
    counted(initial, "transfer undone")
    unchanged("files after the transfer")

    # Each mode says what suits it.
    session.call("mode", "sheet")
    found = counted(initial, "contact sheet", quiz=False)
    assert found["blocks"] == [["Intro", slide_count_label({
        "rendered": None if found["decks"][0]["rendered"] is None else 1, "source": 1, "hidden": 1,
    })]], found

    # A presentation gone from the project leaves its sums.
    third.unlink()
    counted(initial[:2], "presentation removed", quiz=False)
    assert not any("forceLayout" in line for line in session.warnings())


def zoomed_overview(session):
    return json.loads(session.call("workState"))["overview"]


def large_project(folder):
    """800 slides: sections and blocks, either alone, neither, and one long presentation."""
    def deck(name, count, sections, blocks):
        lines = ["---", "format: revealjs", f"duration: {count}min", "---", ""]
        for index in range(count):
            if sections and index % 25 == 0:
                lines += [f"# Section {index // 25 + 1}", ""]
                continue
            if blocks and index % 10 == 1:
                lines += [f"<!-- BLOC: Block {index // 10 + 1} -->", ""]
            lines += [f"## Slide {index + 1}", "", f"- {name}, point {index + 1}", "- another point", ""]
            if blocks and (index % 10 == 9 or index == count - 1 or sections and index % 25 == 24):
                if "".join(lines).count("<!-- BLOC:") > "".join(lines).count("<!-- /BLOC"):
                    lines += ["<!-- /BLOC -->", ""]
        return "\n".join(lines)

    for name, count, sections, blocks in (("CM1", 400, True, True), ("CM2", 100, True, False),
                                          ("CM3", 100, False, True), ("CM4", 100, False, False),
                                          ("CM5", 100, True, True)):
        (folder / name).mkdir(parents=True)
        (folder / name / "index.qmd").write_text(deck(name, count, sections, blocks))


def time_scenario(session):
    """Adaptive lanes, the shared time scale, live resizing and transactional duration entry."""
    first = (DECK.replace("format: revealjs", "format: revealjs\nduration: 6min")
             .replace("<!-- BLOC: Intro -->", "<!-- BLOC: Intro -->\n<!-- duration: 3min -->")
             .replace("## Alpha\n", "## Alpha\n<!-- duration: 1min -->\n"))
    session.first.write_text(first)
    session.second.write_text("---\nformat: revealjs\nduration: 30s\n---\n\n"
                              "## Delta\n<!-- duration: 45s -->\n\nd\n")
    for name in ("CM3", "CM4"):
        (session.course / "CM" / name).mkdir()
    (session.course / "CM/CM3/index.qmd").write_text(
        '---\nformat: revealjs\nduration: 3min\n---\n\n## Start\n<!-- duration: soon -->\n\n'
        '## Hidden {visibility="hidden"}\n<!-- duration: 99min -->\n\n'
        '## Hidden again {visibility="hidden"}\n\n'
        '## Zero\n<!-- duration: 0s -->\n\n'
        '## Check\n<!-- duration: 1min -->\n\n'
        '::: {.quiz}\n\n- [a]{.correct}\n\n::: {.answer}\n\nBecause.\n\n:::\n\n:::\n')
    (session.course / "CM/CM4/index.qmd").write_text(
        '---\nformat: revealjs\n---\n\n'
        '<!-- BLOC -->\n<!-- title: Activity -->\n<!-- duration: 30 -->\n\n'
        '## Exercise\n\nWork\n\n<!-- /BLOC -->\n\n'
        '<!-- BLOC: Reserve -->\n<!-- duration: 2min -->\n\n'
        '## Briefing\n<!-- duration: 30s -->\n\nRead\n'
        '<!-- BLOC: Detail -->\n\n## Detail slide\n\n<!-- /BLOC -->\n\n<!-- /BLOC -->\n')
    session.wait(lambda s: True, "window")
    session.call("set", "toolsOpen", "false")
    session.call("set", "overview", "true")
    session.call("openFolder", session.course)

    def layout():
        return json.loads(session.call("timelineState"))

    def wait(predicate, label):
        return session.until(lambda: (lambda line: line if line and predicate(line) else None)(layout()),
                             label, 30, layout)

    def fills(line, count):
        return len(line["tracks"]) == count and abs(line["bodyHeight"] - line["contentHeight"]) < 1 \
            and all(abs(track["height"] - (line["bodyHeight"] / count - 1)) < 1 for track in line["tracks"])

    session.call("resizeHeight", 1100)
    four = wait(lambda line: fills(line, 4) and len(line["tracks"][3]["blocks"]) == 3,
                "four tracks fill the body")
    activity = four["tracks"][3]
    assert activity["total"] == 32 * 60 and activity["target"] is None
    assert [block["width"] for block in activity["blocks"]] == [30 * four["unit"], 2 * four["unit"], four["unit"]]
    exercise = next(cell for cell in activity["cells"] if cell["title"] == "Exercise")
    assert exercise["width"] == 30 * four["unit"] and not exercise["untimed"]
    reserve, detail = activity["blocks"][1:]
    briefing = next(cell for cell in activity["cells"] if cell["title"] == "Briefing")
    assert briefing["x"] == reserve["x"] and detail["x"] == briefing["x"] + four["unit"]
    assert not activity["issues"]

    session.call("resizeHeight", 650)
    compact = wait(lambda line: line["contentHeight"] > line["bodyHeight"] + 1, "tracks overflow at their minimum")
    assert all(track["height"] >= 84 for track in compact["tracks"]), compact
    session.call("timelineWheel", 400, -360, 0)
    wait(lambda line: line["scrollY"] > 0, "vertical scrolling when tracks overflow")
    session.call("resizeHeight", 1100)
    wait(lambda line: fills(line, 4) and line["scrollY"] == 0, "tracks fill again without scrolling")
    session.call("toggleDisplayed", "CM3")
    session.call("toggleDisplayed", "CM4")
    two = wait(lambda line: fills(line, 2), "two tracks fill the body")
    assert two["tracks"][0]["height"] > four["tracks"][0]["height"] * 1.9
    session.call("dragSplitter", "workSplitter", 0, -80)
    taller = wait(lambda line: fills(line, 2) and line["bodyHeight"] > two["bodyHeight"] + 70,
                  "tracks adapt to the preview splitter")
    session.call("resizeHeight", 1230)
    wait(lambda line: fills(line, 2) and line["bodyHeight"] > taller["bodyHeight"], "tracks adapt to the window")
    session.settle()

    def cell(line, track, title):
        return next((item for item in line["tracks"][track]["cells"] if item["title"] == title), {})

    def check_ratio(line):
        for item in (item for item in line["tracks"][0]["cells"] if item["ready"] and item["pictured"]):
            width, height, native_width, native_height = item["image"]
            assert min(width, height) > 0 and abs(width / height - native_width / native_height) < 0.02, item

    session.call("pressRow", "CM/CM1/index.qmd", "Alpha", "false")
    timed = wait(lambda line: cell(line, 0, "Beta").get("ready"), "time axis")
    one, two = timed["tracks"]
    unit = timed["unit"]
    path = "CM/CM1/index.qmd"
    assert one["total"] == 360 and one["target"] == 360 and one["summary"] == "0:00 left"
    assert [block["width"] for block in one["blocks"]] == [3 * unit, 2 * unit]
    assert cell(timed, 0, "Alpha")["width"] == cell(timed, 0, "Beta")["width"] == 1.5 * unit
    assert all(not item["untimed"] and item["x"] == timed["headerWidth"] and item["width"] == unit
               for item in (cell(timed, 0, "Welcome"), cell(timed, 1, "Delta")))
    assert two["total"] == 60 and two["summary"].startswith("0:30 over")
    assert "0:00" in [mark[0] for mark in timed["marks"]]
    assert one["blocks"][0]["boundary"] == 4 and one["blocks"][0]["boundaryHeight"] > one["blocks"][0]["height"]
    check_ratio(timed)

    session.call("set", "timelineZoom", "20")
    compact = wait(lambda line: line["unit"] == 20 and not cell(line, 0, "Alpha").get("pictured", True),
                   "compact block cells")
    assert cell(compact, 0, "Alpha")["ground"] == cell(compact, 0, "Beta")["ground"]
    assert cell(compact, 0, "Welcome")["width"] == compact["unit"]
    session.call("pressRow", path, "Beta", "false")
    preview_hash = json.loads(session.call("previewState"))["slide"]
    assert preview_hash
    session.call("pressRow", path, "Intro", "false")
    selected = wait(lambda line: line["tracks"][0]["blocks"][0]["selected"], "block selected")
    assert selected["tracks"][0]["blocks"][0]["border"] == 2
    for title in ("Alpha", "Beta"):
        slide = cell(selected, 0, title)
        assert not slide["highlightCovered"] and slide["border"] == 0
        assert slide["ground"] == cell(compact, 0, title)["ground"]
    assert session.call("resizeBlockHold", path, "Intro", 20, "true").strip() == "Intro"
    draft = wait(lambda line: line["draft"] == 240, "live compact block resize")
    assert not draft["dragging"] and session.first.read_text() == first
    assert cell(draft, 0, "Alpha")["width"] == cell(draft, 0, "Beta")["width"] == 40
    assert draft["tracks"][0]["blocks"][1]["x"] == compact["tracks"][0]["blocks"][1]["x"] + 20
    assert draft["tracks"][0]["blocks"][1]["width"] == 40
    session.call("release", 0)
    resized = first.replace("<!-- duration: 3min -->", "<!-- duration: 4:00 -->")
    session.wait(lambda s: session.first.read_text() == resized and s["selection"] == ["b1"],
                 "only the selected block duration changed")
    assert json.loads(session.call("previewState"))["slide"] == preview_hash
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == first, "original QMD restored exactly")
    session.call("undo", "true")
    session.wait(lambda s: session.first.read_text() == resized, "block duration redone")

    session.call("toggleDisplayed", "CM3")
    quiz = wait(lambda line: len(line["tracks"]) == 3 and cell(line, 2, "Quiz · Check"), "quiz on the main ruler")
    assert quiz["tracks"][2]["total"] == 180 and not quiz["tracks"][2]["issues"]
    first_hidden, second_hidden = (cell(quiz, 2, title) for title in ("Hidden", "Hidden again"))
    assert first_hidden["untimed"] and second_hidden["untimed"]
    assert first_hidden["x"] == second_hidden["x"] == cell(quiz, 2, "Zero")["x"]
    assert first_hidden["y"] != second_hidden["y"]
    assert not cell(quiz, 2, "Quiz · Check")["untimed"]
    quiz_path = "CM/CM3/index.qmd"
    previews = set()
    for title in ("Hidden", "Hidden again", "Zero"):
        session.call("pressRow", quiz_path, title, "false")
        wait(lambda line: cell(line, 2, title).get("selected"), f"clicked {title}")
        preview = json.loads(session.call("previewState"))
        assert preview["visible"] and preview["slide"]
        previews.add(preview["slide"])
    assert len(previews) == 3
    session.call("key", LEFT)
    wait(lambda line: cell(line, 2, "Hidden again").get("selected"), "keyboard reaches the previous hidden slide")
    quiz_file = session.course / quiz_path
    original_quiz = quiz_file.read_text()
    session.call("pointerDrag", quiz_path, "Zero", quiz_path, "Start", "0.25")
    session.until(lambda: quiz_file.read_text().index("## Zero") < quiz_file.read_text().index("## Start"),
                  "slide moved structurally")
    session.call("undo", "false")
    session.until(lambda: quiz_file.read_text() == original_quiz, "slide drag undone byte for byte")
    session.call("pressRow", path, "Alpha", "true")
    assert session.call("pick", "Edit planned duration…").strip() == "false"
    session.call("key", ESCAPE)

    session.call("set", "timelineZoom", str(unit))
    assert session.call("resizeBlockHold", path, "Second", unit, "false").strip() == "Second"
    wait(lambda line: line["draft"] == 180, "draft for the final block")
    session.call("key", ESCAPE)
    session.call("release", 0)
    wait(lambda line: line["draft"] is None and line["tracks"][0]["total"] == 420, "Escape cancels")
    assert session.first.read_text() == resized
    assert session.call("resizeBlockHold", path, "Second", unit, "false").strip() == "Second"
    session.call("release", 0)
    inserted = resized.replace("<!-- BLOC: Second -->", "<!-- BLOC: Second -->\n<!-- duration: 3:00 -->")
    session.wait(lambda s: session.first.read_text() == inserted, "new block comment inserted at release")
    session.call("undo", "false")
    session.wait(lambda s: session.first.read_text() == resized, "Undo removes inserted comment byte for byte")
    session.call("undo", "true")
    session.wait(lambda s: session.first.read_text() == inserted, "Redo reinserts the comment")
    session.call("pressRow", path, "Second", "true")
    assert session.call("pick", "Reset duration").strip() == "true"
    session.wait(lambda s: session.first.read_text() == resized, "Reset removes only the block duration")
    wait(lambda line: line["tracks"][0]["total"] == 420, "one minute per slide restored for the block")

    session.call("set", "overview", "false")
    session.call("select", "Intro", "single")
    session.wait(lambda s: s["editor"].startswith("<!-- BLOC: Intro -->"), "block source in Editor")
    session.call("edit", 1, 1, json.dumps("<!-- duration: 5 -->\n"))
    edited = resized.replace("<!-- duration: 4:00 -->", "<!-- duration: 5 -->")
    session.wait(lambda s: session.first.read_text() == edited, "Editor duration saved exactly")
    session.call("set", "overview", "true")
    wait(lambda line: line["tracks"][0]["blocks"][0]["width"] == 5 * unit, "Editor budget appears on Timeline")



def scale_scenario(session):
    """800 slides: startup, switching, scrolling, pictures on demand, cancellation and closing."""
    session.course = session.directory / "courses/Large"
    large_project(session.course)
    session.wait(lambda s: True, "window")
    session.call("set", "overview", "true")
    start = time.monotonic()
    session.call("openFolder", session.course)
    session.until(lambda: len(overview(session)["views"]) == 5 and all(column["rows"] for column in overview(session)["views"]),
                  "five columns", 60)
    print(f"scale: Overview of 800 slides shown {(time.monotonic() - start) * 1000:.0f} ms after opening", flush=True)
    session.wait(lambda s: s["render"] == "ok", "first render", 120)
    print(f"scale: first presentation rendered after {time.monotonic() - start:.1f} s", flush=True)
    # The Timeline pictures the slides on screen, not the 800.
    pictured(session)
    session.quiet(2)        # what must not happen: captures nothing asked for
    count, _ = cached(session)
    assert count < 120, ("captured unasked", count)
    print(f"scale: {count} thumbnail(s) after opening; memory {memory(session)}", flush=True)
    session.call("watchGaps")
    measure_modes(session, "scale")
    print(f"scale: longest interface gap while switching {float(session.call('longestGap')):.0f} ms", flush=True)
    session.call("mode", "timeline")
    session.settle()
    # Along the tracks and across the scales.
    session.call("watchGaps")
    start = time.monotonic()
    for step in range(1, 21):
        session.call("scrollBoard", 0, step / 25)
    for unit in (3, 12, 48, 160, 64):
        session.call("set", "timelineZoom", str(unit))
    elapsed = time.monotonic() - start
    cells = sum(len(track["cells"]) for track in json.loads(session.call("timelineState"))["tracks"])
    print(f"scale: timeline, 20 jumps and 5 scales in {elapsed:.1f} s, longest interface gap "
          f"{float(session.call('longestGap')):.0f} ms, {cells} cells alive of 800", flush=True)
    assert cells < 200, ("cells out of sight were made", cells)
    pool = json.loads(session.call("timelinePoolReuse"))
    assert 0 < pool["before"] < pool["after"] and pool["retained"] == pool["before"], pool
    session.call("scrollBoard", 0, 0.6)
    timed = json.loads(session.call("timelineState"))
    assert timed["scrollX"] > 0 and timed["tracks"][0]["total"] == 24000, timed
    assert sum(len(track["cells"]) for track in timed["tracks"]) < 200
    session.call("scrollBoard", 0, 0)
    start = time.monotonic()
    session.call("set", "overview", "false")
    start = time.monotonic()
    session.call("set", "overview", "true")
    print(f"scale: back to Overview, timeline, {(time.monotonic() - start) * 1000:.0f} ms", flush=True)
    session.settle()

    before, _ = cached(session)
    start = time.monotonic()
    session.call("mode", "sheet")
    session.until(lambda: json.loads(session.call("pictures"))["ready"] >= 1, "a first picture", 90)
    first = time.monotonic() - start
    shown = pictured(session)
    print(f"scale: first picture {first * 1000:.0f} ms, {shown['rows']} on screen {time.monotonic() - start:.1f} s",
          flush=True)
    session.quiet(2)        # the margin kept around the screen is captured too, and no more
    count, size = cached(session)
    print(f"scale: {count - before} captured for the Contact Sheet, cache {count} files {size / 1e6:.1f} MB; memory "
          f"{memory(session)}", flush=True)
    assert count < 120, ("captures beyond what is in view", count)

    # Repeated real mouse moves on a large deck reuse the same preview and loaded pictures.
    path = "CM1/index.qmd"
    sources = json.loads(session.call("pictures"))["sources"]
    session.call("dragHold", path, "Slide 2", path, "Slide 3", 0.5)
    drag_appearance(session, path, "Slide 2")
    visual = lambda: json.loads(session.call("dragAppearance", path, "Slide 2"))
    snapshot = visual()["snapshot"]
    session.call("watchGaps")
    for step in range(24):
        session.call("moveHeld", 6 if step % 2 == 0 else -6, 0)
    gap = float(session.call("longestGap"))
    assert visual()["snapshot"] == snapshot and visual()["dimmed"], "drag preview was replaced"
    assert json.loads(session.call("pictures"))["sources"] == sources, "drag changed thumbnail sources"
    assert gap < 120, ("interface gap during drag in ms", gap)
    print(f"scale: 24 drag moves, longest interface gap {gap:.0f} ms, same preview and thumbnails", flush=True)
    session.call("keyWith", ESCAPE, 0)
    session.call("release", 0)
    assert visual() is None

    # Scrolling through: what is passed over is given up.
    session.call("watchGaps")
    start = time.monotonic()
    for step in range(1, 41):
        session.call("scrollBoard", 0, step / 50)
    scrolled = time.monotonic() - start
    gap = float(session.call("longestGap"))
    start = time.monotonic()
    pictured(session, "pictures where the scroll stopped")
    print(f"scale: 40 jumps in {scrolled:.1f} s, longest interface gap {gap:.0f} ms, pictures where it stopped "
          f"after {(time.monotonic() - start) * 1000:.0f} ms", flush=True)
    session.quiet(2)
    after, size = cached(session)
    print(f"scale: {after - count} captured over that scroll of 320 slides", flush=True)
    assert after - count < 160, ("obsolete requests were served", after - count)
    count = after

    # Editing while pictures are captured.
    session.call("scrollBoard", 0, 0.9)
    session.call("set", "overview", "false")
    session.call("watchGaps")
    round_trips = []
    for _ in range(20):
        start = time.monotonic()
        session.call("type", "x")
        round_trips.append(time.monotonic() - start)
    print(f"scale: typing while capturing, longest keystroke {max(round_trips) * 1000:.0f} ms, gap "
          f"{float(session.call('longestGap')):.0f} ms", flush=True)
    session.wait(lambda s: not s["dirty"] and not s["inFlight"] and s["render"] == "ok", "saved", 120)

    # Every presentation on screen at once, then closed while pictures are being captured.
    session.call("set", "overview", "true")
    session.call("resize", 1800)
    session.until(lambda: json.loads(session.call("widths"))["window"] == 1800, "resized")
    session.call("scrollBoard", 1, 0.4)
    count, _ = cached(session)
    session.until(lambda: cached(session)[0] > count, "captures under way", 60)
    print(f"scale: memory at the end {memory(session)}; cache {cached(session)[0]} files "
          f"{cached(session)[1] / 1e6:.1f} MB", flush=True)
    start = time.monotonic()
    session.call("close")
    session.process.wait(10)
    session.until(lambda: not session.leftovers(), "processes left while capturing", 3, session.leftovers)
    print(f"scale: closed during capture in {(time.monotonic() - start) * 1000:.0f} ms", flush=True)


def assistant_contexts_scenario(session):
    """Physical extension identity, scoped requests, guarded review and selective invalidation."""
    course = session.directory / "contexts"
    shared = session.directory / "shared-extensions"
    shared.mkdir()
    subprocess.run(["git", "init", "-q", str(shared)], check=True, env=session.env)
    git_head = (shared / ".git/HEAD").read_bytes()
    extension = shared / "proof"
    extension.mkdir()
    (extension / "_extension.yml").write_text(
        "title: Proof\nversion: 1.0.0\ncontributes:\n  shortcodes:\n    - proof.lua\n"
    )
    lua = extension / "proof.lua"

    def shortcode(word):
        return f'return {{ proof = function() return pandoc.Str("{word}") end }}\n'

    lua.write_text(shortcode("SharedOne"))
    outside = session.directory / "outside.txt"
    outside.write_text("external file")
    (extension / "outside.txt").symlink_to(outside)
    (extension / "cycle").symlink_to(shared, target_is_directory=True)
    (shared / "second").mkdir()
    (shared / "second/style.css").write_text("/* second extension */\n")
    documents = {}
    for name in ("alpha", "beta", "ordinary", "missing"):
        project = course / name
        project.mkdir(parents=True)
        (project / "_quarto.yml").write_text("project:\n  type: default\n")
        doc = project / f"{name}.qmd"
        doc.write_text(f"---\nformat: revealjs\n---\n\n## {name}\n\n"
                       + ("{{< proof >}}\n" if name in {"alpha", "beta"} else "Local text\n"))
        documents[name] = doc
        if name in {"alpha", "beta"}:
            (project / "_extensions").symlink_to(shared, target_is_directory=True)
        elif name == "ordinary":
            (project / "_extensions").mkdir()
            (project / "_extensions/notes.md").write_text("Ordinary extension notes\n")
    companion = course / "alpha/companion.qmd"
    companion.write_text("---\nformat: revealjs\n---\n\n## Companion\n\nOther slides.\n")
    originals = {path: path.read_bytes() for path in (*documents.values(), companion)}
    (course / "alpha/unsafe.txt").symlink_to(outside)

    # Stand in at the existing request boundary. A release file controls when
    # a request completes, so a project change happens with the request active.
    tools = session.directory / "bin"
    tools.mkdir()
    request_file = session.directory / "request.json"
    release = session.directory / "release.json"
    mock = tools / "assistant.py"
    mock.write_text(f"""import json
from pathlib import Path
import sys
import time

request = json.loads(sys.stdin.readline())
for kind in ("models", "quota"):
    if request.get(kind):
        rows = [{{"id": "test-model", "label": "Test Model", "efforts": ["low", "high"]}}] if kind == "models" else []
        print(json.dumps({{kind: rows}}), flush=True)
        sys.exit()
target = Path({str(request_file)!r})
target.with_suffix(".tmp").write_text(json.dumps(request))
target.with_suffix(".tmp").replace(target)
answer = Path({str(release)!r})
print(json.dumps({{"progress": "Synthetic provider working"}}), flush=True)
while not answer.is_file():
    time.sleep(0.03)
result = json.loads(answer.read_text())
answer.unlink()
print(json.dumps({{"result": result}}), flush=True)
""")
    wrapper = tools / "python3"
    wrapper.write_text(f"""#!/bin/sh
case "$2" in
    */src/assistant/assistant_request.py) exec "{sys.executable}" "{mock}" ;;
    *) exec "{sys.executable}" "$@" ;;
esac
""")
    wrapper.chmod(0o755)
    session.env["PATH"] = f"{tools}{os.pathsep}{session.env['PATH']}"
    session.restart()

    def state():
        return json.loads(session.call("assistantContextState"))

    def wait_state(test, what):
        return session.until(lambda: (current if test(current := state()) else None), what, 15, state)

    def context(name):
        scope = {"Lecture": "document"}.get(name, name.lower())
        session.accepted("click", "Assistant context")
        session.accepted("pick", name)
        return wait_state(lambda s: s["activeScope"] == scope, name)

    def geometry(name):
        return json.loads(session.call("controlGeometry", name) or "null")

    def below(upper, lower):
        return upper[1] + upper[3] <= lower[1] + 1

    def show(name):
        choose(session, f"{name}/{name}.qmd")
        session.wait(lambda s: s["doc"] == str(documents[name]) and s["render"] == "ok", name, 45)

    def page(name, word, after=0):
        def rendered():
            for path in (session.directory / "xdg/cache").rglob(f"{name}.html"):
                if "_qwb" in path.parts and path.stat().st_mtime_ns > after and word in path.read_text():
                    return path
            return None
        return session.until(rendered, f"{name} renders {word}", 30)

    def ask(text):
        request_file.unlink(missing_ok=True)
        session.call("ask", text)
        session.until(request_file.is_file, "mock provider receives request")
        return json.loads(request_file.read_text())

    def reply(answer, replacement=""):
        request = json.loads(request_file.read_text())
        result = {"answer": answer, "replacement": replacement}
        if request["executionContext"]["mode"] == "extensions":
            result["sourceFile"] = "proof/proof.lua" if replacement else ""
        release.write_text(json.dumps(result))

    session.wait(lambda s: True, "empty window")
    session.call("openFolder", course)
    session.wait(lambda s: s["doc"] == str(documents["alpha"]) and s["render"] == "ok", "first context", 60)
    alpha = page("alpha", "SharedOne")
    mirror = alpha.parents[1]
    assert (mirror / "_extensions/proof/proof.lua").is_file()
    assert not any((mirror / path).exists() for path in
                   ("unsafe.txt", "_extensions/.git", "_extensions/proof/outside.txt", "_extensions/proof/cycle"))
    session.call("showAssistant", 1)
    first = state()
    assert first["execution"]["directory"] == str(course / "alpha") and first["scope"] == "slide", first
    assert [entry["label"] for entry in first["scopes"]] == [
        "Slide", "Selection", "Block", "Lecture", "Project", "Extensions"]
    for provider, label in (("codex", "Codex"), ("claude", "Claude Code")):
        session.accepted("click", "Provider")
        session.accepted("pick", label)
        wait_state(lambda s: s["provider"] == provider, label + " selected")
    context("Lecture")
    session.call("compose", "Alpha draft")
    session.accepted("click", "Model")
    session.accepted("pick", "Test Model")
    session.until(lambda: geometry("Reasoning"), "model enables reasoning")
    provider, quota, choice, prompt, effort, model, send = map(geometry,
        ("Provider", "Usage —", "Assistant context", "Message", "Reasoning", "Model", "Send message"))
    provider_rule = geometry("assistantProviderSeparator")
    composer_rule = geometry("assistantComposerSeparator")
    assert below(provider, provider_rule) and below(provider_rule, composer_rule) and below(composer_rule, choice)
    assert provider_rule[0] == composer_rule[0] and provider_rule[2] == composer_rule[2] >= prompt[2]
    assert provider[0] < quota[0] and abs(provider[1] - quota[1]) < provider[3]
    assert below(choice, prompt) and below(prompt, effort) and below(prompt, model)
    assert prompt[0] <= effort[0] < model[0] < send[0] <= prompt[0] + prompt[2] - send[2] + 1
    assert send[2:] == [34, 34] and state()["sendRadius"] == 17, send
    ext = context("Extensions")
    assert ext["execution"]["directory"] == str(shared)
    assert ext["execution"]["logical"] == str(course / "alpha/_extensions")
    assert ext["execution"]["gitRoot"] == str(shared)
    assert not geometry("Extension source")
    request = ask("Explain this shortcode.")
    assert request["executionContext"]["directory"] == str(shared)
    context_data = request["context"]
    assert context_data["availableSources"] == ["proof/_extension.yml", "proof/proof.lua", "second/style.css"]
    sources = {entry["name"]: entry["source"] for entry in context_data["sources"]}
    assert sources["proof/proof.lua"] == shortcode("SharedOne") and "second/style.css" in sources
    assert "document" not in context_data

    show("beta")
    assert state()["waiting"] and state()["execution"]["identity"] == ext["execution"]["identity"]
    beta = page("beta", "SharedOne")
    context("Project")
    assert state()["draft"] == "" and state()["history"] == []
    show("ordinary")
    ordinary = context("Extensions")
    assert ordinary["execution"]["gitRoot"] == "" and ordinary["execution"]["directory"].endswith("/ordinary/_extensions")
    assert not ordinary["waiting"]
    show("missing")
    unavailable = state()
    assert not unavailable["extensions"] and unavailable["mode"] == "project"
    assert not next(entry["enabled"] for entry in unavailable["scopes"] if entry["id"] == "extensions")
    reply("The shared shortcode returns text.")
    show("beta")
    wait_state(lambda s: s["mode"] == "extensions" and any(
        turn["reply"] == "The shared shortcode returns text." for turn in s["history"]), "response in shared session")
    context("Project")
    show("alpha")
    wait_state(lambda s: s["draft"] == "Alpha draft" and s["scope"] == "document", "original project session")

    context("Project")
    project_request = ask("Compare the presentations.")
    assert project_request["executionContext"]["directory"] == str(course / "alpha")
    assert project_request["context"]["scope"] == "Whole project"
    assert {row["path"] for row in project_request["context"]["presentations"]} == {"alpha.qmd", "companion.qmd"}
    show("beta")
    assert not state()["waiting"] and state()["history"] == []
    reply("Answer for Alpha only.")
    show("alpha")
    wait_state(lambda s: any(turn["reply"] == "Answer for Alpha only." for turn in s["history"]),
               "project response stayed in Alpha")

    def shared_invalidations():
        def events():
            return json.loads(session.call("extensionInvalidations"))
        expected = sorted(map(str, (documents["alpha"], documents["beta"], companion)))
        actual = session.until(lambda: (rows if len(rows := events()) >= len(expected) else None),
                               "invalidation in both projects", detail=events)
        assert sorted(actual) == expected, actual

    # A checkout-style replacement invalidates only the presentations using this folder.
    before_alpha, before_beta = alpha.stat().st_mtime_ns, beta.stat().st_mtime_ns
    local_page = page("ordinary", "Local text")
    local_stamp = local_page.stat().st_mtime_ns
    session.call("watchExtensionInvalidations")
    updated = lua.with_suffix(".tmp")
    updated.write_text(shortcode("SharedTwo"))
    updated.replace(lua)
    page("alpha", "SharedTwo", before_alpha)
    shared_invalidations()
    show("beta")
    page("beta", "SharedTwo", before_beta)
    assert local_page.stat().st_mtime_ns == local_stamp

    context("Extensions")
    session.call("watchExtensionInvalidations")
    new_source = shared / "second/new.css"
    new_source.write_text("/* new extension source */")
    shared_invalidations()
    added_request = ask("Which sources are available?")
    assert "second/new.css" in added_request["context"]["availableSources"]
    reply("The folder includes a new CSS source.")
    wait_state(lambda s: not s["waiting"], "inventory question complete")
    session.call("watchExtensionInvalidations")
    new_source.rename(new_source.with_name("renamed.css"))
    new_source.with_name("renamed.css").unlink()
    shared_invalidations()
    edit_request = ask("Edit the shortcode.")
    assert "second/new.css" not in edit_request["context"]["availableSources"]
    reply("Draft ready.", shortcode("Reviewed"))
    wait_state(lambda s: s["proposal"], "extension proposal")
    assert lua.read_text() == shortcode("SharedTwo")
    lua.write_text(shortcode("ExternalEdit"))
    session.accepted("click", "Review changes")
    session.accepted("click", "Apply")
    session.wait(lambda s: any("Git boundary changed" in problem[1] for problem in s["problems"]),
                 "stale extension review rejected")
    assert lua.read_text() == shortcode("ExternalEdit")
    ask("Edit the current shortcode.")
    reply("Replacement ready. Bearer test_token_should_not_persist", shortcode("Reviewed"))
    wait_state(lambda s: s["proposal"], "fresh extension proposal")
    session.accepted("click", "Review changes")
    session.accepted("click", "Apply")
    session.until(lambda: lua.read_text() == shortcode("Reviewed"), "reviewed edit applied",
                  detail=lambda: session.state()["problems"])
    page("beta", "Reviewed")

    session.call("compose", "Persisted extension draft")
    session.call("close")
    session.process.wait(10)
    stored = session.directory / "xdg/state/quarto-workbench/quickshell/workbench/assistant-sessions.json"
    assert stored.stat().st_mode & 0o777 == 0o600
    assert "test_token_should_not_persist" not in stored.read_text()
    session.start()
    session.wait(lambda s: s["doc"] == str(documents["beta"]) and s["render"] == "ok", "workspace restored", 45)
    restored = wait_state(lambda s: s["mode"] == "extensions" and s["draft"] == "Persisted extension draft",
                          "shared session restored")
    assert restored["history"][-1]["reply"] == "Replacement ready. Bearer [redacted]"
    session.call("closeAssistant", 1)
    session.accepted("click", "New session")
    session.accepted("pick", "Reopen last assistant")
    wait_state(lambda s: s["draft"] == "Persisted extension draft", "closed conversation reopened")
    session.accepted("click", "Provider")
    session.accepted("pick", "Codex")
    wait_state(lambda s: s["provider"] == "codex", "Codex selected for extension tools")
    agent_request = ask("Stage a coordinated change across the extension.")
    assert agent_request["extensionAgent"] and agent_request["executionContext"]["directory"] == str(shared)
    plan = []
    for path, text in ((lua, shortcode("AgentReviewed")), (shared / "second/style.css", "/* Agent reviewed */\n")):
        status = path.stat()
        plan.append({"path": path.relative_to(shared).as_posix(), "base": path.read_text(), "text": text,
                     "fileIdentity": [str(status.st_dev), str(status.st_ino), str(status.st_ctime_ns)],
                     "gitRoot": str(shared)})
    plan.append({"path": "second/notes.md", "base": None, "text": "Reviewed together.\n", "gitRoot": str(shared)})
    release.write_text(json.dumps({"answer": "Three sources ready.", "changes": plan}))
    wait_state(lambda s: s["proposal"], "one review for multiple agent edits")
    assert lua.read_text() == shortcode("Reviewed") and not (shared / "second/notes.md").exists()
    session.accepted("click", "Review changes")
    session.accepted("click", "Apply")
    session.until(lambda: all((shared / row["path"]).read_text() == row["text"]
                              for row in plan if (shared / row["path"]).exists())
                  and (shared / "second/notes.md").is_file(), "approved agent changes published")
    assert all(path.read_bytes() == text for path, text in originals.items())
    assert (shared / ".git/HEAD").read_bytes() == git_head and outside.read_text() == "external file"


SCENARIOS = {function.__name__.removesuffix("_scenario"): function for function in (
    smoke_scenario, main_scenario, diagnostics_scenario, interruptions_scenario, resources_scenario,
    columns_scenario, picker_scenario, arrows_scenario, quiz_scenario, hide_scenario, titles_scenario,
    room_scenario, selection_scenario, margin_scenario, sheet_scenario, numbering_scenario, snippets_scenario, presentations_scenario, central_scenario, discovery_scenario,
    interrupted_presentations_scenario, execution_scenario, shutdown_scenario, syntax_scenario, colors_scenario, folding_scenario, signin_scenario,
    assistant_contexts_scenario,
    structure_scenario, timeline_wheel_scenario, wheel_navigation_scenario, modes_scenario, indicators_scenario, time_scenario, scale_scenario)}
NEED_PLUGINS = ("syntax", "colors", "folding", "signin", "timeline_wheel", "wheel_navigation", "assistant_contexts")
# `full` leaves `smoke` out: the main scenario opens with the same assertions.
PROFILES = {"smoke": ["smoke"], "full": [name for name in SCENARIOS if name != "smoke"]}
# Started first when several run at once: the slowest, so that none is left running alone at the end.
LONGEST = ("main", "folding", "diagnostics", "interrupted_presentations", "quiz", "columns", "room",
           "selection", "colors", "snippets")


def keep_failure(session, name):
    """What a failure leaves to look at, outside the temporary directory."""
    kept = Path(tempfile.mkdtemp(prefix=f"qwb-failed-{name}-"))
    (kept / "traceback.txt").write_text(traceback.format_exc())
    shutil.copy(session.directory / "quickshell.log", kept)
    return kept


def run(name, function, plugins, shots):
    """One scenario in a fresh window and directory."""
    start = time.monotonic()
    result = {"name": name, "error": "", "launches": 0, "grabs": 0, "warnings": []}
    session = None
    with tempfile.TemporaryDirectory(prefix="qwb-", ignore_cleanup_errors=True) as directory:
        try:
            session = Session(Path(directory), plugins, native_wheel=name == "wheel_navigation")
            try:
                function(session, shots) if "shots" in inspect.signature(function).parameters \
                    else function(session)
            except Exception as error:
                kept = keep_failure(session, name)
                # The head of the message says what was expected; the rest is in the files.
                result["error"] = f"{type(error).__name__}: {str(error)[:600]}\n  details: {kept}"
            finally:
                session.close()
        except Exception as error:
            result["error"] = result["error"] or f"{type(error).__name__}: {str(error)[:600]}"
        if session:
            result.update(launches=session.launches, grabs=session.grabs, warnings=session.warnings())
    result["seconds"] = time.monotonic() - start
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("screenshots", nargs="?", type=Path, help="directory: take screenshots there")
    parser.add_argument("--plugins", default="", help="QML import path of the built plugins")
    parser.add_argument("--profile", action="append", default=[], choices=PROFILES)
    parser.add_argument("--only", action="append", default=[], help="scenario names, separated by commas")
    parser.add_argument("--project", type=Path, help="a real project: a copy of it is opened")
    parser.add_argument("--jobs", type=int, default=JOBS, help="scenarios run at once (default: %(default)s)")
    parser.add_argument("--list", action="store_true", help="name the scenarios and stop")
    arguments = parser.parse_args()
    if arguments.list:
        print("\n".join(f"{name:28}{(function.__doc__ or '').splitlines()[0]}"
                        for name, function in SCENARIOS.items()))
        return
    names = [name for profile in arguments.profile for name in PROFILES[profile]]
    names += [name for group in arguments.only for name in group.split(",") if name]
    unknown = sorted(set(names) - set(SCENARIOS))
    if unknown:
        parser.error(f"unknown scenarios: {', '.join(unknown)} (see --list)")
    if not names and not arguments.project:
        names = PROFILES["full"]
    names = list(dict.fromkeys(names))
    if not arguments.plugins:
        explicit = [name for name in names if name in NEED_PLUGINS and arguments.only]
        if explicit:
            parser.error(f"{', '.join(explicit)}: --plugins is needed")
        names = [name for name in names if name not in NEED_PLUGINS]
        print("degraded: no --plugins, this is not a qualification")
    for tool in ("qs", "chromium"):
        if not shutil.which(tool):
            sys.exit(f"skipped: {tool} is missing")
    shots = arguments.screenshots and arguments.screenshots.resolve()
    if shots:
        shots.mkdir(parents=True, exist_ok=True)

    jobs = [(name, SCENARIOS[name]) for name in
            sorted(names, key=lambda name: LONGEST.index(name) if name in LONGEST else len(LONGEST))]
    if arguments.project:
        project = arguments.project.resolve(strict=True)
        jobs.append(("project", lambda session: project_scenario(session, project)))
    start = time.monotonic()
    results = []
    with concurrent.futures.ThreadPoolExecutor(max(1, arguments.jobs)) as pool:
        for future in concurrent.futures.as_completed(
                [pool.submit(run, name, function, arguments.plugins, shots) for name, function in jobs]):
            result = future.result()
            results.append(result)
            print(f"{'FAIL' if result['error'] else 'ok':5}{result['name']:28}{result['seconds']:6.1f}s",
                  flush=True)
            if result["error"]:
                print(f"  {result['error']}")
    warnings = sorted(f"{result['name']}: {line}" for result in results for line in result["warnings"])
    if warnings:
        print("\n".join(warnings[:30]))
    failed = [result["name"] for result in results if result["error"]]
    print(f"{len(results) - len(failed)}/{len(results)} scenarios, {sum(r['launches'] for r in results)} launches, "
          f"{sum(r['grabs'] for r in results)} screenshots, {time.monotonic() - start:.1f}s with "
          f"{arguments.jobs} at once")
    if failed:
        sys.exit(f"workbench UI scenario: FAILED ({', '.join(failed)})")
    print("workbench UI scenario: ok")


if __name__ == "__main__":
    main()
