"""Open a temporary course with the same probe in the real graphical session."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

import run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("temporary_course", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    course = args.temporary_course.resolve(strict=True)
    root = args.output.resolve() if args.output else Path(tempfile.mkdtemp(prefix="qwb-desktop-zoom-"))
    root.mkdir(exist_ok=True, parents=True)
    # Reuse disk caches, but compile current instrumentation on every launch.
    capture = Path(tempfile.mkdtemp(prefix="capture-", dir=root))
    run.prepare(capture)
    source = (run.REPO / "shell.qml").read_text().replace(
        "import QtQuick", "import QtQuick\nimport QwbZoom 1.0 as Zoom", 1)
    source = source.replace("    WorkbenchWindow {}", """    WorkbenchWindow {
        id: window
        Component.onCompleted: Qt.callLater(() => Zoom.Probe.attach(window.contentItem.Window.window))
    }
    Timer {
        interval: 16
        repeat: true
        running: true
        onTriggered: Zoom.Probe.mark("heartbeat")
    }
    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: Zoom.Probe.flush()
    }""")
    config = capture / "code/desktop.qml"
    config.write_text(source)
    fd, name = tempfile.mkstemp(prefix="desktop-", suffix=".csv", dir=root)
    os.close(fd)
    raw = Path(name)
    build = subprocess.check_output(
        ["bash", "-c", 'repo=$1; source "$repo/bin/common.sh"; plugins_current', "bash", str(run.REPO)],
        text=True,
    ).strip()
    env = dict(os.environ, QWB_ZOOM_MANUAL="1", QWB_ZOOM_DETAIL="1", QWB_THUMB_TRACE="1",
               QWB_ZOOM_RAW=str(raw), QWB_COURSE=str(course),
               QML_IMPORT_PATH=f"{capture}/qml:{build}/terminal-resources:{build}/qml",
               XDG_CACHE_HOME=str(root / "cache"), XDG_STATE_HOME=str(root / "state"),
               QT_LOGGING_RULES="qt.scenegraph.general=true;qt.scenegraph.time.texture=true;"
                                "qt.scenegraph.time.renderloop=true;qt.scenegraph.time.renderer=true")
    print(f"Trace: {raw}", flush=True)
    with raw.with_suffix(".log").open("w") as log:
        return subprocess.call(["qs", "--path", str(config), "--no-duplicate"],
                               env=env, stdout=log, stderr=subprocess.STDOUT)


if __name__ == "__main__":
    raise SystemExit(main())
