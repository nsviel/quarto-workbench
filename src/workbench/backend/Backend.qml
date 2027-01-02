import QtQuick
import Quickshell
import Quickshell.Io
import "../Logic.js" as Logic

// State published by src/workbench/backend/backend.py and the commands sent to it.
Item {
    id: root
    visible: false

    property var course: null
    property string courseTitle: ""       // as _quarto.yml gives it, "" when it gives none
    property var courseContexts: null
    property var presentations: []        // {path, label, relative}
    property var trees: ({})
    property var before: ({})             // each tree as it was before the last one
    property var thumbs: ({})
    property string current: ""             // the active document
    property var renders: ({})              // document -> state and log of its last render
    readonly property var renderStatus: renders[current] ?? ({state: "idle", log: ""})
    property var resources: ({items: [], root: ""})
    property var completions: ({classes: [], shortcodes: []})
    property bool canUndo: false
    property bool canRedo: false
    property string crash: ""
    property int restarts: 0
    property bool assistantStorageReady: false

    signal ready()
    signal courseOpened()
    signal treeUpdated(string doc)
    // The presentations of the project changed: `renamed` maps old paths to new ones.
    signal relisted(var renamed, var previous)
    signal message(var event)
    signal lost()                   // the worker stopped
    signal restarted()              // another one took its place, knowing nothing

    function send(cmd, args) {
        if (worker.running)
            worker.write(JSON.stringify(Object.assign({cmd}, args || {})) + "\n");
    }

    function patch(name, key, value) {
        root[name] = Object.assign({}, root[name], {[key]: value});
    }

    // What is kept for a presentation goes with it to its new path.
    function follow(renamed) {
        for (const name of ["trees", "thumbs", "renders"]) {
            const next = Object.assign({}, root[name]);
            for (const old in renamed) {
                if (next[old] !== undefined)
                    next[renamed[old]] = next[old];
                delete next[old];
            }
            root[name] = next;
        }
    }

    // Until the next render, or while the document does not compile, an edited slide keeps showing
    // the last thumbnail it had: found by title, else by position.
    function keepThumbs(doc, tree) {
        const previous = trees[doc] ? Logic.slidesOf(trees[doc].tree) : [];
        const known = thumbs[doc] ?? {};
        const kept = {};
        for (const slide of Logic.slidesOf(tree)) {
            if (known[slide.hash])
                continue;
            const before = previous.find(item => item.title && item.title === slide.title && known[item.hash])
                ?? previous.find(item => item.id === slide.id && known[item.hash]);
            if (before)
                kept[slide.hash] = known[before.hash];
        }
        if (Object.keys(kept).length)
            patch("thumbs", doc, Object.assign({}, known, kept));
    }

    function receive(event) {
        if (event.type !== "course" && event.generation !== undefined
                && event.generation !== course?.generation)
            return;
        switch (event.type) {
        case "assistantStorage":
            assistantStorageReady = event.available;
            if (!event.available)
                message({type: "notice", message: "Assistant conversations could not be stored privately."});
            break;
        case "course":
            course = {path: event.path, name: event.name, generation: event.generation};
            canUndo = canRedo = false;
            courseTitle = event.title;
            trees = {};
            before = {};
            thumbs = {};
            renders = {};
            resources = {root: "", items: []};
            courseContexts = event.contexts;
            presentations = event.documents;
            courseOpened();
            break;
        case "courseContexts":
            courseContexts = event.contexts;
            break;
        case "presentations": {
            const previous = presentations;
            courseTitle = event.title;
            follow(event.renamed);
            presentations = event.documents;
            relisted(event.renamed, previous);
            break;
        }
        case "tree":
            keepThumbs(event.doc, event.tree);
            patch("before", event.doc, trees[event.doc]?.tree);
            patch("trees", event.doc, {rev: event.rev, tree: event.tree, lineCount: event.lineCount,
                hasTitle: event.hasTitle, title: event.title, pagetitle: event.pagetitle});
            treeUpdated(event.doc);
            break;
        case "thumbTrace":
            console.info("qwb-thumb", event.phase, event.at, event.ms ?? event.slides, event.files ?? "");
            break;
        case "extensionInvalidated":
            patch("thumbs", event.doc, {});
            patch("renders", event.doc, {state: "stale", log: ""});
            message(event);
            break;
        case "thumbs":
            patch("thumbs", event.doc, Object.assign({}, thumbs[event.doc], event.thumbs));
            break;
        case "render":
            // A running render keeps the last log until it has its own result.
            patch("renders", event.doc, Object.assign({log: renders[event.doc]?.log ?? ""}, event));
            message(event);
            break;
        case "resources":
            resources = event;
            break;
        case "completions":
            completions = event;
            break;
        case "history":
            canUndo = event.undo;
            canRedo = event.redo;
            break;
        default:
            message(event);
        }
    }

    Process {
        id: worker
        command: ["python3", "-B", Quickshell.shellPath("src/workbench/backend/backend.py")]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => {
                let event;
                try {
                    event = JSON.parse(line);
                } catch (_) {
                    return;
                }
                root.receive(event);
            }
        }
        stderr: StdioCollector { id: errors }
        onStarted: {
            if (!root.restarts) {
                root.ready();
                return;
            }
            root.crash = "";
            root.canUndo = false;
            root.canRedo = false;
            root.restarted();
        }
        onExited: code => {
            root.crash = "The backend stopped (exit " + code + "). " + errors.text.slice(-600);
            root.lost();
            // Three times at most: a backend that cannot run is left stopped, with its error shown.
            if (root.restarts < 3) {
                root.restarts++;
                Qt.callLater(() => worker.running = true);
            }
        }
    }
}
