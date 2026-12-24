"""Audit reproductions for Files. Each line says whether a risk of the report was observed.

Synthetic data only, under /tmp and /dev/shm (two filesystems), isolated HOME and XDG
directories, fake clipboard, fake dotfiles-archive, offscreen Quickshell. Observations, not
tests: a fix is expected to turn "observed" into "not observed".

    python3 -B tests/session/files/audit/robustness.py
"""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.dont_write_bytecode = True
from test_files import CONFIG, FAKE_COPY, FAKE_PASTE  # noqa: E402

HELPER = CONFIG / "src/core/files/files.py"
spec = importlib.util.spec_from_file_location("files", HELPER)
files = importlib.util.module_from_spec(spec)
sys.modules["files"] = files
spec.loader.exec_module(files)

# python3 as FileJobs finds it: logs each call, and slows copies down when SLOW is set.
SHIM = f"""#!/usr/bin/python3
import os, sys, time
arguments = sys.argv[1:]
with open(os.environ["CALLS"], "a") as log:
    log.write(" ".join(arguments[1:]) + "\\n")
if not (os.environ.get("SLOW") and arguments[-1] == "run"):
    os.execv("/usr/bin/python3", ["python3", *arguments])
import importlib.util
spec = importlib.util.spec_from_file_location("files", arguments[1])
files = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(files)
files.CHUNK = 65536
add = files.Progress.add
files.Progress.add = lambda self, size: (time.sleep(0.05), add(self, size))[1]
files.main(["run"])
"""
# dotfiles-archive that takes two seconds to mount, and says how it ended.
ARCHIVE = """#!/bin/sh
echo "$1 $2" >> "$CALLS.archive"
[ "$1" = attach ] || exit 0
trap 'echo terminated >> "$CALLS.archive"; exit 0' TERM
sleep 2 & wait $!
echo completed >> "$CALLS.archive"
echo '{"error": "synthetic"}'
"""


def say(identifier, observed, detail):
    print(f"{identifier:5} {'observed    ' if observed else 'not observed'} {detail}", flush=True)


def quiet(function, *arguments):
    with contextlib.redirect_stdout(io.StringIO()):
        return function(*arguments)


def helper_cases(root, other):
    # A move to another filesystem, while something else writes into the source.
    source = root / "move/project"
    source.mkdir(parents=True)
    (source / "old.txt").write_text("v1")
    original, depth = files.copy_entry, []

    def late_writer(entry, target, progress):
        depth.append(1)
        original(entry, target, progress)
        depth.pop()
        if not depth:       # The whole tree is copied, the source not yet removed.
            (source / "old.txt").write_text("v2 written during the move")
            (source / "new.txt").write_text("created during the move")

    with mock.patch.object(files, "copy_entry", late_writer):
        answer = quiet(files.run, {"op": "move", "sources": [str(source)], "target": str(other), "policy": "ask"})
    moved = other / "project"
    lost = not source.exists() and not (moved / "new.txt").exists() and (moved / "old.txt").read_text() == "v1"
    say("R2", lost, f"cross-device move: concurrent write and new file deleted with the source, errors={answer['errors']}")

    # A cut and paste clears the clipboard even if it changed during the move.
    fake = root / "bin"
    fake.mkdir()
    for name, body in (("wl-copy", FAKE_COPY), ("wl-paste", FAKE_PASTE)):
        (fake / name).write_text(body)
        (fake / name).chmod(0o700)
    clipboard = root / "clipboard"
    (root / "cut").mkdir()
    (root / "cut/a").write_text("a")
    (root / "into").mkdir()
    with mock.patch.dict(os.environ, {"PATH": f"{fake}:/usr/bin:/bin", "CLIP": str(clipboard)}):
        quiet(files.run, {"op": "clip", "sources": [str(root / "cut/a")], "cut": True})

        def copies_elsewhere(entry, target):
            subprocess.run(["wl-copy", "--type", "text/plain-marker"], input=b"something else", check=True)
            os.rename(entry, target)

        with mock.patch.object(files, "rename_noreplace", copies_elsewhere):
            quiet(files.run, {"op": "paste", "target": str(root / "into")})
    say("R9", not clipboard.exists(), "cut-paste: clipboard content copied during the move is cleared")

    # Opening many files stops silently.
    calls = []
    with mock.patch.object(files, "command", lambda arguments, **_: calls.append(arguments) or ""):
        answer = files.open_files([f"/x/{n}" for n in range(30)])
    say("R5", len(calls) == 20 and not answer["errors"], f"open 30 files: {len(calls)} opened, errors={answer['errors']}")

    # A killed helper leaves its staging folder (documented).
    (root / "big").write_bytes(bytes(8 << 20))
    (root / "kill").mkdir()
    environment = dict(os.environ, SLOW="1", CALLS=str(root / "calls.kill"))
    shim = root / "shim"
    shim.write_text(SHIM)
    shim.chmod(0o700)
    process = subprocess.Popen([shim, "-IB", HELPER, "run"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               env=environment, text=True)
    process.stdin.write('{"op": "copy", "sources": ["%s"], "target": "%s"}\n' % (root / "big", root / "kill"))
    process.stdin.flush()
    time.sleep(1)
    process.kill()
    process.wait()
    left = [path.name for path in (root / "kill").iterdir()]
    say("R1", any(name.startswith(".dotfiles-partial-") for name in left), f"SIGKILL during a copy leaves {len(left)} hidden staging folder")


def environment_of(root, **extra):
    home, run, fake = root / "home", root / "run", root / "bin"
    for directory in (home / ".local/bin", run, fake):
        directory.mkdir(parents=True, exist_ok=True)
    run.chmod(0o700)
    for path, body in ((fake / "python3", SHIM), (fake / "wl-copy", FAKE_COPY), (fake / "wl-paste", FAKE_PASTE)):
        path.write_text(body)
        path.chmod(0o700)
    environment = dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(run), PATH=f"{fake}:/usr/bin:/bin",
                       CLIP=str(root / "clipboard"), CALLS=str(root / "calls"), TEST_DATA=str(root / "data"),
                       QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                       DBUS_SESSION_BUS_ADDRESS=f"unix:path={root}/no-bus", **extra)
    for name in ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE"):
        environment.pop(name, None)
    for kind in ("CONFIG", "STATE", "CACHE", "DATA"):
        environment[f"XDG_{kind}_HOME"] = str(home / kind.lower())
    return environment


def harness_of(root, name):
    harness = root / "harness"
    harness.mkdir(parents=True)
    shutil.copy(HERE / name, harness / "shell.qml")
    (harness / "src").symlink_to(CONFIG / "src")
    return harness


def browser_cases(root):
    data = root / "data"
    for name in ("old.zip", "selection", "gone", "work"):
        (data / name).mkdir(parents=True)
    for path in ("old.zip/inside", "selection/a.txt", "gone/file", "archive.tar"):
        (data / path).write_text("x")
    environment = environment_of(root)
    harness = harness_of(root, "robustness.qml")
    tool = root / "home/.local/bin/dotfiles-archive"

    def run(phase):
        done = subprocess.run(["quickshell", "-p", harness], env=dict(environment, PHASE=phase),
                              capture_output=True, text=True, timeout=120)
        for line in done.stdout.splitlines():
            if "OBSERVE " in line:
                identifier, observed, detail = line.split("OBSERVE ", 1)[1].split(" ", 2)
                say(identifier, observed == "yes", detail.strip())
            elif "ERROR" in line:
                print(line.strip())

    run("without-tool")
    tool.write_text(ARCHIVE)
    tool.chmod(0o700)
    run("with-tool")
    log = root / "calls.archive"
    time.sleep(3)
    ended = log.read_text().split() if log.exists() else []
    say("R12", "terminated" not in ended and "completed" not in ended,
        f"panel destroyed while attaching: helper {'terminated' if 'terminated' in ended else 'completed' if 'completed' in ended else 'killed without cleanup'}")


def lifecycle_case(root, how):
    """What becomes of a copy when the shell reloads or stops."""
    data = root / "data"
    (data / "into").mkdir(parents=True)
    (data / "big").write_bytes(bytes(6 << 20))      # About five seconds with the slow shim.
    environment = environment_of(root, SLOW="1", PHASE="copy")
    harness = harness_of(root, "robustness.qml")
    process = subprocess.Popen(["quickshell", "-p", harness], env=environment, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, start_new_session=True)
    try:
        for line in process.stdout:
            if "COPYING" in line:
                break
        time.sleep(1.5)
        if how == "reload":
            with open(harness / "shell.qml", "a") as handle:
                handle.write("// reload\n")
        else:
            process.send_signal(getattr(signal, how))
            process.wait(10)
        reloaded = ""
        if how == "reload":
            for line in process.stdout:
                if "RELOADED" in line:
                    reloaded = " " + line.split("RELOADED ", 1)[1].strip()
                    break
        time.sleep(9)
        names = sorted(path.name for path in (data / "into").iterdir())
        complete = (data / "into/big").exists() and (data / "into/big").stat().st_size == 6 << 20
        staging = [name for name in names if name.startswith(".dotfiles-partial-")]
        say("R1", not complete, f"{how} during a copy: complete={complete} staging_left={len(staging)}{reloaded}")
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(process.pid, signal.SIGKILL)
        process.wait()


def main():
    with tempfile.TemporaryDirectory(prefix="dotfiles-files-audit.") as temporary, \
            tempfile.TemporaryDirectory(prefix="dotfiles-files-audit.", dir="/dev/shm") as second:
        root, other = Path(temporary), Path(second)
        assert root.stat().st_dev != other.stat().st_dev, "two filesystems are needed"
        helper_cases(root, other)
        browser_cases(root / "browser")
        for how in ("reload", "SIGTERM", "SIGKILL"):
            lifecycle_case(root / how, how)


if __name__ == "__main__":
    main()
