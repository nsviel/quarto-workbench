"""Isolated Timeline benchmarks using the existing native Workbench test session."""
import argparse
import concurrent.futures
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import json

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
spec = importlib.util.spec_from_file_location("workbench_test", REPO / "tests/integration/workbench/run.py")
test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(test)
SCENARIOS = ("in", "out", "alternate", "vertical", "combined", "scroll", "loading", "rapid", "first")


def patch(code):
    def edit(path, transform):
        file = code / "src/workbench" / path
        file.write_text(transform(file.read_text()))

    def qml(source):
        return source.replace("import QtQuick\n", "import QtQuick\nimport QwbZoom 1.0 as Zoom\n", 1)

    def timeline(source):
        s = qml(source).replace("    id: root\n",
            '    id: root\n    Component.onCompleted: Zoom.Probe.watchRegion("timeline", root)\n', 1)
        s = s.replace("        id: pointer\n",
            '        id: pointer\n        Component.onCompleted: Zoom.Probe.watchRegion("timeline_body", pointer)\n')
        s = s.replace("        id: along\n",
            '        id: along\n'
            '        Component.onCompleted: Zoom.Probe.watchRegion("timeline_scrollbar", along)\n')
        s = s.replace("        id: durationHandle\n",
            '        id: durationHandle\n'
            '        Component.onCompleted: Zoom.Probe.watchRegion("duration_handle", durationHandle)\n')
        s = s.replace("    function resizePool(pool, size) {", """    function resizePool(pool, size) {
        if (traceThumbnails && size !== pool.count)
            Zoom.Probe.mark("pool_resize", pool.count, size);""")
        s = s.replace("    readonly property var layout: {", """    readonly property var layout: {
        if (traceThumbnails) Zoom.Probe.mark("layout_begin", bodyHeight);
        try {""")
        s = s.replace("    readonly property real contentHeight: layout.length", """    readonly property real contentHeight: layout.length""")
        end = s.index("    readonly property real contentHeight: layout.length")
        close = s.rindex("    }", 0, end)
        s = s[:close] + """        } finally {
            if (traceThumbnails) Zoom.Probe.mark("layout_end");
        }
""" + s[close:]
        for name, signature, event in (("zoomTo", "value, x", "geometry"), ("wheel", "event", "handler"),
                                       ("windowOf", "number, axis", "range")):
            marker = f"    function {name}({signature}) {{"
            if marker not in s and name == "windowOf":
                continue
            start = s.index(marker) + len(marker)
            finish = s.index("\n    }", start)
            s = (s[:start] + f'\n        if (traceThumbnails) Zoom.Probe.mark("{event}_begin");\n        try {{'
                 + s[start:finish] + f'\n        }} finally {{\n            if (traceThumbnails) Zoom.Probe.mark("{event}_end", unit, scrollX);\n        }}' + s[finish:])
        s = s.replace("    onUnitChanged: if (!zoomSettle.running) app.prioritize()", """    onUnitChanged: {
        if (traceThumbnails) Zoom.Probe.mark("unit", unit, scrollX);
        if (!zoomSettle.running) app.prioritize();
    }""")
        s = s.replace("            root.loadingThumbnail = best;", """            if (root.traceThumbnails) Zoom.Probe.mark("admit", root.pendingThumbnails.size);
            root.loadingThumbnail = best;""")
        return s

    def cell(source):
        return qml(source).replace("    Component.onCompleted: thumbnailScheduler?.queueThumbnail(root)", """    Component.onCompleted: {
        if (thumbnailScheduler?.traceThumbnails) Zoom.Probe.mark("delegate_create", at);
        thumbnailScheduler?.queueThumbnail(root);
    }""").replace("    Component.onDestruction: thumbnailScheduler?.forgetThumbnail(root)", """    Component.onDestruction: {
        if (thumbnailScheduler?.traceThumbnails) Zoom.Probe.mark("delegate_destroy", at);
        thumbnailScheduler?.forgetThumbnail(root);
    }""").replace("        onStatusChanged: {", """        onStatusChanged: {
            if (root.thumbnailScheduler?.traceThumbnails) Zoom.Probe.mark("image_status", status, root.at);""").replace(
        '        objectName: "thumbnail"', '''        objectName: "thumbnail"
        onSourceChanged: if (root.thumbnailScheduler?.traceThumbnails)
            Zoom.Probe.mark("image_source", root.at, String(source).length)''')

    def worker(source):
        return source.replace("import threading", """import threading
def zoom_trace(event, value=0, slide=0):
    if TRACE_THUMBS and os.environ.get("QWB_ZOOM_RAW"):
        with open(os.environ["QWB_ZOOM_RAW"] + ".worker", "a") as out:
            print(f"{time.monotonic_ns()},{threading.get_native_id()},0,{event},{value},{slide}", file=out)
""").replace("        for item in wanted:", '        zoom_trace("wanted", len(wanted))\n        for item in wanted:').replace(
        "            self.deck.capture(index, Path(target))", """            zoom_trace("capture_begin", index)
            try:
                self.deck.capture(index, Path(target))
            finally:
                zoom_trace("capture_end", index)""")
    edit("structure/Timeline.qml", timeline)
    edit("structure/SlideCell.qml", cell)
    edit("structure/ContactSheet.qml", lambda s: qml(s).replace("    id: root\n",
        '    id: root\n    Component.onCompleted: Zoom.Probe.watchRegion("sheet", root)\n', 1).replace(
        "        onWheel: wheel => root.wheel(wheel)",
        '        onWheel: wheel => { Zoom.Probe.mark("sheet_wheel"); root.wheel(wheel); }'))
    edit("backend/backend.py", worker)
    edit("WorkbenchWindow.qml", lambda s: qml(s).replace('                            objectName: "overview"',
        '                            objectName: "overview"\n'
        '                            Component.onCompleted: Zoom.Probe.watchRegion("overview", board)').replace(
        "                        id: preview\n",
        '                        id: preview\n                        Component.onCompleted: Zoom.Probe.watchRegion("preview", preview)\n').replace(
        "            const wanted = window.structure.previewed();",
        '            if (trace) Zoom.Probe.mark("preview_begin");\n            const wanted = window.structure.previewed();').replace(
        '            if (trace)\n                console.info("qwb-thumb preview-priority"', '            if (trace) Zoom.Probe.mark("preview_end");\n            if (trace)\n                console.info("qwb-thumb preview-priority"'))


IPC = """
        function zoomAttach(): void { Zoom.Probe.attach(mouse.Window.window); }
        function zoomStatus(): string {
            const line = named(window.contentItem, "timeline");
            return JSON.stringify({visible: !!line?.visible, height: line?.height ?? 0,
                tracks: line?.tracks.length ?? 0, unit: line?.unit ?? 0});
        }
        function zoomStart(scenario: string, axis: string, seconds: int): void {
            Zoom.Probe.mark("pass_begin");
            zoomBench.tick = 0;
            window.timelineTime = axis === "Time";
            if (!window.overview) {
                Zoom.Probe.mark("overview_open");
                mouse.keyClick(Qt.Key_O, Qt.ControlModifier | Qt.ShiftModifier, 0);
            }
            Qt.callLater(() => {
                const line = named(window.contentItem, "timeline");
                if (!line?.visible) {
                    Zoom.Probe.mark("invalid_timeline");
                    Zoom.Probe.flush();
                    return;
                }
                zoomBench.timeline = line;
                if (scenario !== "first")
                    line.zoomTo(scenario === "out" ? 225 : scenario === "in" ? 3.2 : 55);
                zoomBench.scenario = scenario;
                zoomBench.tick = 0;
                zoomBench.verticalStep = 0;
                zoomBench.due = Zoom.Probe.milliseconds();
                zoomBench.finish = zoomBench.due + seconds * 1000;
                zoomBench.start();
            });
        }
        function zoomDone(): bool { return zoomBench.tick > 0 && !zoomBench.running; }
"""


class Session(test.Session):
    def __init__(self, directory, plugins, shell, detail, profile=None):
        self.bench_shell = shell
        self.detail = detail
        self.profile = profile
        self.trial = 0
        super().__init__(directory, plugins)

    def start(self):
        if self.profile:
            self.env.update(XDG_CACHE_HOME=str(self.profile / "xdg/cache"),
                            XDG_STATE_HOME=str(self.profile / "xdg/state"))
        self.env.update(QWB_ZOOM_RAW=str(self.directory / f"process-{self.trial}.csv"),
                        QWB_ZOOM_DETAIL=str(int(self.detail)), QWB_THUMB_TRACE=str(int(self.detail)),
                        QT_LOGGING_RULES="qt.scenegraph.general=true;qt.scenegraph.time.texture=true")
        self.trial += 1
        (self.directory / "config/shell.qml").write_text(self.bench_shell)
        super().start()


def run_case(root, plugins, shell, course, axis, scenario, seconds, detail, project):
    key = f"{course}-{axis}-{scenario}" + ("" if detail else "-control")
    target = root / key
    target.mkdir()
    session = Session(target, plugins, shell, detail)
    try:
        session.course = target / "courses" / course
        if course == "Large":
            test.large_project(session.course)
        else:
            shutil.copytree(project, session.course, ignore=shutil.ignore_patterns(*test.CACHES))
        if axis == "Time" and course == "BigData":
            for path in session.course.rglob("*.qmd"):
                text = path.read_text()
                if "format: revealjs\n" in text:
                    path.write_text(text.replace("format: revealjs\n", "format: revealjs\nduration: 90min\n", 1))
        meta = {}
        for cache in ("cold", "memory", "disk"):
            if cache == "cold":
                session.wait(lambda s: True, "window")
                session.call("zoomAttach")
                session.call("openFolder", session.course)
            elif cache == "disk":
                session.restart()
                session.wait(lambda s: True, "restarted window")
                session.call("zoomAttach")
                if not session.state()["doc"]:
                    session.call("openFolder", session.course)
            session.wait(lambda s: bool(s["doc"]), "course initialized", 90)
            if scenario != "first":
                session.call("set", "overview", "true")
                session.until(lambda: json.loads(session.call("zoomStatus"))["tracks"] >= (5 if course == "Large" else 4),
                              "Timeline tracks", 60)
            else:
                session.call("set", "overview", "false")
            files = test.cached(session)[0]
            session.call("zoomStart", scenario, axis, seconds)
            session.until(lambda: session.call("zoomDone").strip() == "true", cache, seconds + 25)
            meta[cache] = [files, test.cached(session)[0], json.loads(session.call("zoomStatus"))]
            (target / "metadata.json").write_text(json.dumps(meta, indent=2))
            print(key, cache, meta[cache], flush=True)
    finally:
        session.close()


def prepare(root):
    code = root / "code"
    code.mkdir()
    shutil.copytree(REPO / "src", code / "src")
    patch(code)
    test.CONFIG = code
    native = root / "qml/QwbZoom"
    native.mkdir(parents=True)
    shutil.copy(HERE / "qmldir", native)
    subprocess.run(["/usr/lib/qt6/moc", str(HERE / "probe.cpp"), "-o", str(native / "probe.moc")], check=True)
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "Qt6Quick", "Qt6Qml"], text=True).split()
    subprocess.run(["c++", "-std=c++17", "-O2", "-shared", "-fPIC", "-I", str(native),
                    str(HERE / "probe.cpp"), "-o", str(native / "libzoomprobe.so"), *flags], check=True)
    return benchmark_shell(), str(native.parent)


def benchmark_shell():
    shell = (REPO / "tests/integration/workbench/shell.qml").read_text()
    shell = shell.replace("import QtTest", "import QtTest\nimport QwbZoom 1.0 as Zoom", 1)
    shell = shell.replace("    IpcHandler {", (HERE / "driver.qml.txt").read_text() + "\n    IpcHandler {", 1)
    shell = shell.replace("        function watchGaps()", IPC + "\n        function watchGaps()", 1)
    test.SIGNATURES.update(zoomAttach=[], zoomStatus=[], zoomStart=["string", "string", "int"], zoomDone=[])
    return shell


def recover_disk(root, plugins, shell, course, axis, scenario, seconds):
    target = root / f"{course}-{axis}-{scenario}"
    metadata = target / "metadata.json"
    if not metadata.is_file():
        return
    meta = json.loads(metadata.read_text())
    if "disk" in meta or "memory" not in meta:
        return
    directory = Path(tempfile.mkdtemp(prefix="r-", dir=target))
    session = Session(directory, plugins, shell, True, profile=target)
    try:
        session.course = target / "courses" / course
        session.wait(lambda s: True, "restarted window")
        session.call("zoomAttach")
        if not session.state()["doc"]:
            session.call("openFolder", session.course)
        session.wait(lambda s: bool(s["doc"]), "cached course reopened", 90)
        if scenario != "first":
            session.call("set", "overview", "true")
            session.until(lambda: json.loads(session.call("zoomStatus"))["tracks"] >= (5 if course == "Large" else 4),
                          "Timeline tracks", 60)
        else:
            session.call("set", "overview", "false")
        cache = target / "xdg/cache/quarto-workbench/thumbs"
        files = len(list(cache.glob("*.*")))
        session.call("zoomStart", scenario, axis, seconds)
        session.until(lambda: session.call("zoomDone").strip() == "true", "disk", seconds + 25)
        meta["disk"] = [files, len(list(cache.glob("*.*"))), json.loads(session.call("zoomStatus"))]
        print(target.name, "disk", meta["disk"], flush=True)
    finally:
        session.close()
    for name in ("", ".worker"):
        trace = directory / f"process-0.csv{name}"
        if trace.is_file():
            shutil.copyfile(trace, target / f"process-1.csv{name}")
    metadata.write_text(json.dumps(meta, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--project", required=True, type=Path)
    parser.add_argument("--plugins", required=True, help="Existing native Workbench QML imports")
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--courses", nargs="+", default=["BigData", "Large"])
    parser.add_argument("--axes", nargs="+", default=["Slides", "Time"])
    parser.add_argument("--scenarios", nargs="+", choices=SCENARIOS, default=SCENARIOS)
    parser.add_argument("--control", action="store_true", help="Run the minimal instrumentation control")
    parser.add_argument("--recover-disk", action="store_true", help="Retry unfinished disk passes after a stopped run")
    args = parser.parse_args()
    root = args.output.resolve()
    root.mkdir(parents=True, exist_ok=True)
    if args.recover_disk:
        test.CONFIG = root / "code"
        shell, imports = benchmark_shell(), str(root / "qml")
    else:
        shell, imports = prepare(root)
    plugins = args.plugins + ":" + imports
    failures = []
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        action = recover_disk if args.recover_disk else run_case
        trailing = () if args.recover_disk else (not args.control, args.project)
        cases = {pool.submit(action, root, plugins, shell, course, axis, scenario, args.seconds,
                             *trailing): (course, axis, scenario)
                 for course in args.courses for axis in args.axes for scenario in args.scenarios}
        for item in concurrent.futures.as_completed(cases):
            try:
                item.result()
            except Exception as error:
                print("FAILED", cases[item], repr(error), flush=True)
                failures.append(cases[item])
    (root / ("disk-failures.json" if args.recover_disk else "failures.json")).write_text(json.dumps(failures))
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
