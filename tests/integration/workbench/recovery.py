"""Desktop recovery qualification with the real offscreen window and no screenshots."""
import hashlib
import json
import os
from pathlib import Path
import shlex
import signal
import sys
import tempfile

from run import Session

PLUGINS = sys.argv[1]


def backend_pid(session):
    workers = [pid for pid in session.leftovers()
               if b"backend.py" in Path(f"/proc/{pid}/cmdline").read_bytes()]
    assert len(workers) == 1, workers
    return workers[0]


def show(session, title="Alpha"):
    session.wait(lambda s: True, "window")
    if session.state()["doc"] != str(session.first):
        session.call("openFolder", session.course)
    session.wait(lambda s: s["doc"] == str(session.first), "document")
    session.call("select", title, "single")
    session.wait(lambda s: f"## {title}" in s["editor"] and not s["dirty"], title)
    session.call("cursor", len(json.loads(session.call("editorState"))["text"]))


def recovery_files(session):
    return list((session.directory / "xdg/state").rglob("*-index.qmd"))


def close_and_kill(session):
    worker = backend_pid(session)
    session.process.kill()
    session.process.wait(10)
    try:
        os.kill(worker, signal.SIGKILL)
    except ProcessLookupError:
        pass
    session.gone()


def closure(session):
    show(session)
    session.call("typeAndClose", " immediate")
    assert session.process.wait(10) == 0
    assert "first text immediate" in session.first.read_text()
    session.start()
    show(session)
    worker = backend_pid(session)
    os.kill(worker, signal.SIGSTOP)
    try:
        session.call("typeAndClose", " slow")
        session.wait(lambda s: "Closing paused" in s["notice"], "close blocked while save is pending", 5)
    finally:
        try:
            os.kill(worker, signal.SIGCONT)
        except ProcessLookupError:
            pass
    session.wait(lambda s: not s["dirty"] and not s["inFlight"], "slow save finished")
    assert "first text immediate slow" in session.first.read_text()
    session.call("close")
    assert session.process.wait(10) == 0


def abrupt_autosave(session):
    show(session)
    original = session.first.read_bytes()
    os.kill(backend_pid(session), signal.SIGSTOP)
    session.call("type", " pending")
    session.wait(lambda s: s["inFlight"], "autosave submitted")
    close_and_kill(session)
    session.start()
    show(session)
    assert session.first.read_bytes() == original
    assert not recovery_files(session)
    print("forced termination before persistence loses the pending buffer and preserves the prior file")


def external_changes(session):
    show(session)
    session.call("type", " pending-modification")
    external = session.first.read_text().replace("first text", "external text")
    session.first.write_text(external)
    session.wait(lambda s: json.loads(session.call("editorState"))["readOnly"], "conflict")
    session.until(lambda: any("pending-modification" in p.read_text() for p in recovery_files(session)),
                  "conflict recovery", 10)
    assert session.first.read_text() == external
    assert session.call("click", "Load the file").strip() == "true"
    show(session)
    session.call("type", " pending-deletion")
    session.first.unlink()
    session.until(lambda: bool(json.loads(session.call("workState"))["gone"]), "removed document recovery", 10)
    copies = {p: hashlib.sha256(p.read_bytes()).digest() for p in recovery_files(session)}
    assert any("pending-deletion" in p.read_text() for p in copies)
    session.call("close")
    session.process.wait(10)
    session.start()
    session.wait(lambda s: True, "window reopened")
    assert all(hashlib.sha256(p.read_bytes()).digest() == digest for p, digest in copies.items())
    assert not session.first.exists()


def transfer_interruption(session):
    marker = session.directory / "destination-published"
    tools = session.directory / "bin"
    tools.mkdir()
    wrapper = tools / "inject.py"
    wrapper.write_text("""
import os
from pathlib import Path
import runpy
import signal
import sys
entry = sys.argv[1]
sys.path.insert(0, str(Path(entry).parent))
import project
exchange = project.exchange
def pause(directory, temporary, name):
    exchange(directory, temporary, name)
    folder = Path(os.readlink(f"/proc/self/fd/{directory}"))
    if folder.name == "CM2" and name == "index.qmd":
        Path(os.environ["QWR_MARKER"]).touch()
        os.kill(os.getpid(), signal.SIGSTOP)
project.exchange = pause
runpy.run_path(entry, run_name="__main__")
""")
    python = tools / "python3"
    python.write_text("#!/bin/sh\n"
                      'if [ "$2" = "${2%backend.py}backend.py" ] && [ -n "$QWR_MARKER" ]; then\n'
                      f'  exec {shlex.quote(sys.executable)} -B {shlex.quote(str(wrapper))} "$2"\n'
                      "fi\n"
                      f'exec {shlex.quote(sys.executable)} "$@"\n')
    python.chmod(0o700)
    session.env.update(PATH=f"{tools}{os.pathsep}{session.env['PATH']}", QWR_MARKER=str(marker))
    session.restart()
    show(session)
    original = session.first.read_bytes()
    session.call("transferForRecovery")
    session.until(marker.exists, "destination published while source is intact", 10)
    assert session.first.read_bytes() == original
    assert "first text" in session.second.read_text()

    worker = backend_pid(session)
    try:
        try:
            session.call("close")
        except RuntimeError:
            pass
        session.process.wait(10)
    finally:
        try:
            os.kill(worker, signal.SIGKILL)
        except ProcessLookupError:
            pass
    session.gone()
    snapshots = {path: path.read_bytes() for path in session.course.rglob(".qwb-recovery/*")}
    assert original in snapshots.values()
    session.env.pop("QWR_MARKER")
    session.start()
    show(session)
    session.wait(lambda s: any("Recovery copies" in item[1] for item in s["problems"]),
                 "restart recovery diagnostic", 8)
    assert all(path.read_bytes() == content for path, content in snapshots.items())
    assert session.first.read_bytes() == original and "first text" in session.second.read_text()


def run_case(case):
    with tempfile.TemporaryDirectory(prefix="qwr-", ignore_cleanup_errors=True) as directory:
        session = Session(Path(directory), PLUGINS)
        try:
            case(session)
            print(case.__name__, "passed", flush=True)
        except Exception:
            session.log.flush()
            print((session.directory / "quickshell.log").read_text()[-5000:], file=sys.stderr)
            raise
        finally:
            session.close()


if __name__ == "__main__":
    for case in (closure, abrupt_autosave, external_changes, transfer_interruption):
        if len(sys.argv) < 3 or case.__name__ in sys.argv[2:]:
            run_case(case)
