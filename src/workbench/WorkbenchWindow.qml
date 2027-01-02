pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "../ui" as Shared
import "../assistant"
import "../files"
import "../platform"
import "Logic.js" as Logic
import "structure"
import "editor"
import "backend"
import "diagnostics"
import "dock"
import "layout"

FloatingWindow {
    id: window

    title: "Quarto Workbench"
    color: Shared.Config.surfacePanel
    implicitWidth: 1500
    implicitHeight: 900
    minimumSize: Qt.size(720, 480)

    // Selection
    property string doc: ""
    property var selection: []
    property string lead: ""              // the far end of a range extended from `primary`
    property var clipboard: null          // what the structure has cut or copied: {doc, cut, marks}
    // The rows waiting to be moved by a paste.
    readonly property var cutIds: {
        const data = clipboard?.cut ? backend.trees[clipboard.doc] : null;
        return data ? Logic.marked(data.tree, clipboard.marks) : [];
    }
    property var folded: []               // marks of the folded branches, over an operation
    property string primary: ""
    property var expanded: ({})
    // Layout
    // Three columns: the structure, the work on the slides, the tools. The sides fold.
    property bool structureOpen: true
    property bool toolsOpen: true
    property bool overview: false       // in place of the editor and the slide
    // Project -> mode of its Overview. A contact sheet was once called "thumbnails".
    property var modes: ({})
    readonly property string overviewMode: ["sheet", "thumbnails"].includes(modes[backend.course?.path])
        ? "sheet" : "timeline"
    property real timelineZoom: 64          // pixels per planned minute
    // Project -> the presentations left out of its Overview: a new one is shown.
    property var leftOut: ({})
    readonly property var excluded: leftOut[backend.course?.path] ?? []
    readonly property var displayed: presentations.filter(item => !excluded.includes(item.path))
    // What the project and each presentation are called where one is chosen.
    readonly property string projectName: backend.courseTitle
        || (backend.course?.path.split("/").filter(Boolean).slice(-2).join(" / ") ?? "")
    readonly property var shortNames: Logic.shortNames(presentations, backend.trees, backend.courseTitle)
    // The blocks closed in the contact sheet, for as long as the window.
    property var closedGroups: ({})
    property bool dockOpen: true
    // The pane taking its whole column for a while: "upper", "lower" or "".
    property string workMaximized: ""
    property bool dockMaximized: false
    // Layout above Overview, independent of Editor.
    property string overviewMaximized: ""
    property real overviewShare: 0
    property bool overviewAssistantOpen: true
    property real overviewAssistantShare: 0.28
    property string dockKind: "assistant"
    property string diagnosticsKind: "log"
    // Shares of the window width for the sides, the work taking the rest, then of its column for
    // the lower pane, 0 while its splitter has not been moved.
    property real structureShare: 0.2
    property real toolsShare: 0.28
    property real editorShare: 0
    property real dockShare: 0
    property real resourceBrowserShare: 0
    // Presentation -> structural selection and independent Slide target.
    property var visits: ({})

    // The opened folder is the project. A presentation is a document: the active one is `doc`.
    // The active presentation is listed as long as it holds typing, its file gone or not.
    property var orphan: null
    readonly property var presentations: orphan ? backend.presentations.concat([orphan])
        : backend.presentations

    // Content of the selected slide, to find it again when lines move under it.
    property string followed: ""
    // The preview has its own target. Selecting a block only changes the structure and editor.
    property var previewTarget: null
    property int part: -1
    readonly property int previewPart: part < (previewNode()?.parts?.length ?? 0) ? part : -1
    readonly property int currentPart: previewTarget?.doc === doc
        && previewTarget.id === selectionSlide(primary)?.id ? previewPart : -1
    property var saved: ({})
    property string statusNotice: ""
    // What could not be done, newest first, for the Errors tab.
    property var problems: []
    property var pendingSelect: null
    property var pendingSources: ({})
    property var assistantSaveWaiters: ({})
    property int assistantSourceToken: 0
    property var closing: false
    onDisplayedChanged: if (overview) Qt.callLater(board.rebuild)
    onOverviewChanged: {
        // A structure going out of sight hands the keyboard to the one taking its place: no key
        // acts from a tree that is not seen. Looked at once the change is done, the editor having
        // perhaps taken the keyboard meanwhile.
        Qt.callLater(() => {
            const hidden = overview ? tree : board;
            for (let item = content.Window.activeFocusItem; item; item = item.parent) {
                if (item === hidden) {
                    focusTree();
                    break;
                }
            }
        });
    }

    // --- Persistence ----------------------------------------------------------------------------

    readonly property var persisted: ({
        // Without an open folder, what was last worked on is kept as it is.
        course: backend.course?.path ?? saved.course ?? "",
        doc: backend.course ? doc : saved.doc ?? "",
        primary: backend.course ? primary : saved.primary ?? "",
        hash: backend.course ? anchorSlide(primary)?.hash ?? "" : saved.hash ?? "",
        expanded, structureOpen, toolsOpen, overview, dockOpen,
        workMaximized, dockMaximized, structureShare, toolsShare, editorShare, dockShare,
        resourceBrowserShare, dockKind, diagnosticsKind, modes, leftOut,
        overviewMaximized, overviewShare, overviewAssistantOpen, overviewAssistantShare, timelineZoom,
        visits: doc ? Object.assign({}, visits, {[doc]: currentVisit()}) : visits
    })
    property bool restored: false
    onPersistedChanged: if (restored) saveState.restart()

    Timer {
        id: saveState
        interval: 800
        onTriggered: stateFile.setText(JSON.stringify(window.persisted))
    }

    FileView {
        id: stateFile
        path: Paths.quickshellState("workbench/state.json")
        blockLoading: true
        atomicWrites: true
        blockWrites: true
        printErrors: false
    }

    Component.onCompleted: {
        try {
            saved = JSON.parse(stateFile.text() || "{}") || {};
        } catch (_) {
            saved = {};
        }
        for (const name in persisted)
            if (!["course", "doc", "primary", "hash"].includes(name) && saved[name] !== undefined)
                window[name] = saved[name];
        if (saved.dockMaximized === undefined)
            dockMaximized = saved.toolsMaximized === "lower";
        // The render log was once a tab of the dock.
        if (dockKind === "log")
            dockKind = "assistant";
    }

    onVisibleChanged: if (!visible) {
        closing = true;
        if (restored)
            stateFile.setText(JSON.stringify(persisted));
        if (editor.recoveredForClose) {
            Qt.quit();
            return;
        }
        quitFallback.start();
        if (editor.gone)
            editor.flush();
        editor.whenSaved(() => {
            if (closing) {
                quitFallback.stop();
                Qt.quit();
            }
        }, "quit");
    }
    Timer {
        id: quitFallback
        interval: 1500
        onTriggered: {
            if (editor.recoveredForClose || (!editor.dirty && !editor.inFlight)) {
                Qt.quit();
                return;
            }
            closing = false;
            window.visible = true;
            window.notify("Closing paused while the editor has unsaved changes.");
        }
    }

    // --- Working folder --------------------------------------------------------------------------

    // Only a folder chosen here or given on the command line is ever opened.
    function openFolder(path) {
        editor.whenSaved(() => {
            remember();
            backend.send("open", {course: path});
        }, "open");
    }

    // --- Presentations ---------------------------------------------------------------------------

    // Before leaving the active presentation or the project.
    function remember() {
        if (restored)
            visits = persisted.visits;
    }

    function slideVisit(target) {
        const node = Logic.find(backend.trees[target.doc]?.tree, target.id);
        return {id: target.id, hash: target.hash, line: node?.start};
    }

    function currentVisit() {
        const data = backend.trees[doc];
        const node = Logic.find(data?.tree, primary);
        const anchor = anchorSlide(primary);
        const preview = previewTarget?.doc === doc
            ? Object.assign(slideVisit(previewTarget), {part: previewPart}) : visits[doc]?.preview ?? null;
        const others = selection.filter(id => id !== primary).map(id => Logic.find(data?.tree, id))
            .filter(Boolean).map(Logic.mark);
        return {id: primary, hash: anchor?.hash ?? "", line: anchor?.start,
            mark: node && node.kind !== "document" && node.kind !== "slide" ? Logic.mark(node) : "",
            others, preview};
    }

    // Where a presentation was left.
    function visitOf(path) {
        return Object.assign({doc: path}, visits[path]);
    }

    function switchPresentation(path) {
        if (path === doc)
            return;
        editor.whenSaved(() => {
            if (!backend.trees[path]) {
                report("This presentation could not be read.", "warning");
                return;
            }
            take(path);
        }, "switch");
    }

    function restoreSlide(data, visit) {
        if (visit.id === "title" && data.hasTitle)
            return {id: "title", hash: "title"};
        const slides = Logic.slidesOf(data.tree);
        const same = Logic.find(data.tree, visit.id);
        if (same?.kind === "slide" && same.hash === visit.hash)
            return same;
        const matching = visit.hash ? slides.find(node => node.hash === visit.hash) : null;
        if (matching)
            return matching;
        if (visit.line !== undefined)
            return Logic.closestSlide(data.tree, visit.line);
        return same?.kind === "slide" ? same : slides[0] ?? null;
    }

    function restorePreview(path, visit) {
        const data = backend.trees[path];
        const node = visit && data ? restoreSlide(data, visit) : null;
        setPreview(path, node, node?.hash === visit?.hash ? visit?.part : -1);
    }

    function resume(visit) {
        const {doc: path, id, hash} = visit;
        const data = backend.trees[path];
        const slide = restoreSlide(data, visit);
        const same = Logic.find(data.tree, id);
        let chosen = slide?.id ?? "doc";
        if (id === "doc") {
            chosen = id;
        } else if (visit.mark || id?.startsWith("b")) {
            const marked = !visit.mark ? "" : same && Logic.mark(same) === visit.mark ? same.id
                : Logic.marked(data.tree, [visit.mark])[0];
            const blocks = slide && slide.hash === hash ? Logic.ancestors(data.tree, slide.id)
                .map(key => Logic.find(data.tree, key))
                .filter(node => node?.kind === "block" && Logic.slidesOf(node)[0]?.id === slide.id) : [];
            chosen = marked || blocks.find(node => node.id === id)?.id || blocks[blocks.length - 1]?.id
                || (same?.kind === "block" && !visit.mark ? same.id : chosen);
        } else if (same && same.kind !== "slide" && slide?.hash === hash
                && Logic.slidesOf(same)[0]?.id === slide?.id) {
            // A legacy section visit stored the hash of its opening slide.
            chosen = same.id;
        }
        const part = slide?.hash === visit.preview?.hash ? visit.preview?.part : -1;
        const ids = chosen === "doc" ? [chosen]
            : [chosen, ...Logic.marked(data.tree, visit.others ?? []).filter(id => id !== chosen)];
        setSelection(path, ids, chosen, true, part);
        if (chosen === "doc" || Logic.find(data.tree, chosen)?.kind === "block")
            restorePreview(path, visit.preview);
        revealSelection();
    }

    // --- Presentations created, renamed or removed -----------------------------------------------

    // The paths of a map from presentation to anything, or of keys under them, renamed.
    function rekeyed(map, renamed) {
        const next = {};
        for (const key in map) {
            const old = Object.keys(renamed).find(path => key === path || key.startsWith(path + "/"));
            next[old ? renamed[old] + key.slice(old.length) : key] = map[key];
        }
        return next;
    }

    function relisted(renamed, previous) {
        const listed = path => backend.presentations.some(item => item.path === path);
        expanded = rekeyed(expanded, renamed);
        closedGroups = rekeyed(closedGroups, renamed);
        visits = rekeyed(visits, renamed);
        const kept = {};
        for (const project in leftOut)
            kept[project] = leftOut[project].map(path => renamed[path] ?? path);
        leftOut = kept;
        tree.renamed(renamed);
        board.renamed(renamed);
        for (const old in renamed)
            forget("render:" + old);
        if (pendingSelect && renamed[pendingSelect.doc])
            pendingSelect = Object.assign({}, pendingSelect, {doc: renamed[pendingSelect.doc]});
        if (previewTarget && renamed[previewTarget.doc])
            previewTarget = Object.assign({}, previewTarget, {doc: renamed[previewTarget.doc]});
        else if (previewTarget && !listed(previewTarget.doc))
            previewTarget = null;
        if (doc && renamed[doc]) {
            const old = doc;
            editor.retarget(old, renamed[old]);
            doc = renamed[old];
            resources.refresh();
            backend.send("completions", {doc});
            notify("Renamed: now " + documentPath(doc) + ".");
        }
        if (doc && listed(doc)) {
            if (orphan) {
                orphan = null;
                editor.found();
            }
        } else if (doc && !orphan) {
            const entry = previous.find(item => item.path === doc);
            if (editor.dirty || editor.inFlight || editor.conflict) {
                orphan = entry ?? null;
                editor.orphan();
                report("Removed or moved while it had unsaved typing: " + (entry?.relative ?? doc), "warning");
            } else {
                leave(previous);
            }
        }
        if (!doc && backend.presentations.length)
            take(backend.presentations[0].path);
        rebuildStructure();
    }

    // Show a presentation where it was left, once it has been read.
    function take(path) {
        expanded = Object.assign({}, expanded, {[path]: true});
        const visit = visitOf(path);
        if (backend.trees[path])
            resume(visit);
        else
            pendingSelect = visit;
    }

    // The active presentation is gone and nothing of it is unsaved: the next one takes its place.
    function leave(previous) {
        const at = previous.findIndex(item => item.path === doc);
        const near = previous.slice(at + 1).concat(previous.slice(0, Math.max(0, at)).reverse());
        const next = near.find(item => backend.presentations.some(other => other.path === item.path));
        const gone = previous[at]?.relative ?? doc;
        orphan = null;
        editor.clear();
        doc = "";
        selection = [];
        primary = "";
        if (next)
            take(next.path);
        notify("Removed: " + gone + (next ? ". Now showing " + next.relative + "." : "."));
    }

    // Typing held for a file that is gone is given up, its recovery copy remaining.
    function abandon() {
        const previous = presentations;
        editor.discard();
        leave(previous);
        rebuildStructure();
    }

    function pickFolder() {
        if (folderPicker.active)
            return;
        folderPicker.previousFocus = content.Window.activeFocusItem;
        folderPicker.start = backend.course?.path ?? Quickshell.env("HOME");
        folderPicker.active = true;
    }

    function closePicker() {
        folderPicker.active = false;
        folderPicker.previousFocus?.forceActiveFocus();
    }

    // What the folder picker shares between its openings. The bar follows its own operations.
    FilesService {
        id: files
        adopting: false
    }

    // --- Data -----------------------------------------------------------------------------------

    Backend {
        id: backend
        current: window.doc
        onReady: {
            const wanted = Quickshell.env("QWB_COURSE") || window.saved.course || "";
            if (wanted)
                send("open", {course: wanted});
            else
                window.restored = true;
        }
        onCourseOpened: {
            const resume = window.saved.course === course.path
                && presentations.some(item => item.path === window.saved.doc);
            window.cancelAssistantSaves("The project changed before the assistant could read the source.");
            for (const callback of Object.values(window.pendingSources))
                callback(null);
            window.pendingSources = ({});
            window.orphan = null;
            window.doc = "";
            window.selection = [];
            window.primary = "";
            window.previewTarget = null;
            window.part = -1;
            window.clipboard = null;
            previewRequest.stop();
            window.refreshPreviews = false;
            window.pendingSelect = null;
            editor.clear();
            window.forget("render:");
            const visit = resume ? Object.assign({id: window.saved.primary, hash: window.saved.hash},
                window.visitOf(window.saved.doc)) : window.visitOf(presentations[0]?.path ?? "");
            const first = visit.doc;
            if (first) {
                window.expanded = Object.assign({}, window.expanded, {[first]: true});
                window.pendingSelect = visit;
            }
            if (!first)
                window.report("No Reveal.js presentation in this folder.", "warning");
            // A folder just chosen is kept at once; a resumed one after its selection is back.
            if (!resume) {
                window.restored = true;
                saveState.restart();
            }
        }
        onTreeUpdated: path => window.treeChanged(path)
        onRelisted: (renamed, previous) => window.relisted(renamed, previous)
        onLost: {
            window.report(backend.crash, "error");
            editor.lost();
            window.presenting = false;
        }
        onRestarted: {
            window.clipboard = null;
            if (!course)
                return;
            // Taken up where it was, then the text not yet written is saved.
            window.saved = JSON.parse(JSON.stringify(window.persisted));
            send("open", {course: course.path});
            editor.flush();
            window.report("The backend was restarted; the undo history is lost.", "warning");
        }
        onMessage: event => window.handle(event)
    }

    function anchorSlide(id) {
        const data = backend.trees[doc];
        if (!data)
            return null;
        if (id === "title")
            return {id: "title", hash: "title"};
        const node = Logic.find(data.tree, id);
        if (!node)
            return null;
        return node.kind === "slide" ? node : Logic.slidesOf(node)[0] ?? null;
    }

    function renderNumbering(path) {
        const render = backend.renders[path];
        return !backend.crash && !(path === doc && sourcePending) && render?.state === "ok"
            && render.rev === backend.trees[path]?.rev ? render : null;
    }

    function selectionSlide(id) {
        const node = Logic.find(backend.trees[doc]?.tree, id);
        return node?.kind === "block" ? null : anchorSlide(id);
    }

    function previewNode() {
        const target = previewTarget;
        return target ? Logic.find(backend.trees[target.doc]?.tree, target.id) : null;
    }

    function setPreview(path, node, shownPart) {
        const previous = previewTarget;
        part = shownPart ?? -1;
        if (node?.id !== previous?.id || node?.hash !== previous?.hash || path !== previous?.doc)
            previewTarget = node ? {doc: path, id: node.id, hash: node.hash} : null;
    }

    function followPreview(path) {
        const target = previewTarget;
        const data = backend.trees[path];
        if (path !== target?.doc || !data)
            return;
        if (target.id === "title") {
            if (!data.hasTitle)
                setPreview(path, null);
            return;
        }
        const current = Logic.find(data.tree, target.id);
        if (current?.hash === target.hash)
            return;
        const matching = Logic.slidesOf(data.tree).find(node => node.hash === target.hash);
        const before = backend.before[path];
        const sameRow = current?.kind === "slide" && before && Logic.shape(before) === Logic.shape(data.tree);
        const previous = Logic.find(before, target.id);
        const closest = previous ? Logic.closestSlide(data.tree, previous.start) : null;
        setPreview(path, matching ?? (sameRow ? current : closest), matching || sameRow ? part : -1);
    }

    // Typing not yet written: what is rendered is behind it.
    readonly property bool sourcePending: editor.dirty || editor.inFlight

    // The slide before or after the one shown. Rendered pages take precedence when mapped.
    function neighbourSlide(direction) {
        const target = previewTarget;
        const data = backend.trees[target?.doc];
        if (!data)
            return "";
        const numbers = renderNumbering(target.doc)?.numbers;
        if (numbers?.[target.id]?.length) {
            const ids = Object.keys(numbers).filter(id => numbers[id].length)
                .sort((a, b) => numbers[a][0] - numbers[b][0]);
            return ids[ids.indexOf(target.id) + direction] ?? "";
        }
        // An unrendered selection can still reach its closest mapped neighbour in source order.
        const ids = (data.hasTitle ? ["title"] : []).concat(Logic.slidesOf(data.tree).map(node => node.id));
        const at = ids.indexOf(target.id);
        for (let index = at + direction; at >= 0 && index >= 0 && index < ids.length; index += direction) {
            if (!numbers || numbers[ids[index]]?.length)
                return ids[index];
        }
        return "";
    }

    function showSlide(id, path = doc) {
        setSelection(path, [id], id);
        revealSelection();
    }

    // ← and → over a slide, from the structure as from Slide. A panel out of sight has no states
    // to show: the neighbouring slide comes at once.
    function browse(direction) {
        if (preview.visible) {
            preview.go(direction);
            return;
        }
        const id = neighbourSlide(direction);
        if (id)
            showSlide(id, previewTarget.doc);
    }

    function browsePreviewWheel(event) {
        preview.browseWheel(event, "timeline");
    }

    function showPart(index) {
        if (previewNode()?.parts?.length)
            part = index;
    }

    // The preview follows the caret among the parts of the slide shown.
    function caretAt(line) {
        const node = primary === "title" || selection.length > 1 ? null : selectionSlide(primary);
        const index = node?.parts ? Logic.partAt(node, line) : -1;
        if (index >= 0)
            part = index;
    }

    // ↑ and ↓ from Slide, as in the structure.
    function walk(step, extend) {
        structure.moveCursor(step, extend);
    }

    // The short name of a presentation, from where it lies; unique in the project.
    function documentLabel(path) {
        return presentations.find(item => item.path === path)?.label ?? "";
    }

    function documentTitle(path) {
        return Logic.title(presentations.find(item => item.path === path), backend.trees);
    }

    // Its path in the project, which tells apart what is named or titled alike.
    function documentPath(path) {
        return presentations.find(item => item.path === path)?.relative ?? "";
    }

    function documentFolder() {
        return doc ? doc.slice(0, doc.lastIndexOf("/")) : Quickshell.env("HOME");
    }

    // Passing information goes to the top bar, a failure to the Errors tab and nowhere else.
    function notify(message, failed) {
        if (failed) {
            report(message, "error");
            return;
        }
        statusNotice = message;
        noticeTimer.restart();
    }

    // The same thing said again is counted rather than listed twice.
    function report(message, severity, key = "") {
        const same = item => item.message === message && item.key === key;
        const count = (problems.find(same)?.count ?? 0) + 1;
        if (severity === "error")
            statusNotice = "";
        problems = [{message, severity, key, count, time: Qt.formatTime(new Date(), "HH:mm:ss")}]
            .concat(problems.filter(item => !same(item))).slice(0, 100);
    }

    // What a later success made obsolete.
    function forget(prefix) {
        problems = problems.filter(item => !item.key.startsWith(prefix));
    }
    Timer {
        id: noticeTimer
        interval: 8000
        onTriggered: window.statusNotice = ""
    }

    // --- Selection ------------------------------------------------------------------------------

    function setSelection(path, ids, main, showSource, shownPart) {
        const changedDocument = path !== doc;
        if (changedDocument) {
            // Another presentation is only shown once what was typed here is in its file: should
            // that fail, the window stays with the text.
            if (editor.dirty || editor.inFlight) {
                editor.whenSaved(() => setSelection(path, ids, main, showSource, shownPart), "switch");
                return;
            }
            remember();
            // The tree shows this presentation alone: it comes unfolded.
            expanded = Object.assign({}, expanded, {[path]: true});
        }
        doc = path;
        selection = ids;
        primary = main;
        lead = main;
        const slide = selectionSlide(main);
        followed = slide?.hash ?? "";
        if (main !== "doc" && Logic.find(backend.trees[path]?.tree, main)?.kind !== "block")
            setPreview(path, slide, shownPart);
        // Selection is painted by the views. Only a document switch changes the tree rows.
        if (changedDocument)
            tree.rebuild();
        if (showSource !== false)
            // The caret goes to the part asked for, after the line that opens it.
            showSelection(currentPart < 0 ? undefined
                : slide.parts[currentPart].start + (currentPart ? 1 : 0));
        if (changedDocument) {
            render();
            resources.refresh();
            backend.send("completions", {doc: path});
        } else {
            prioritize();
        }
    }

    function showSelection(caretLine) {
        const data = backend.trees[doc];
        const range = Logic.editorRange(data, selection, primary);
        if (primary === "title" && data) {
            const first = data.tree.children[0];
            editor.show(doc, 0, first ? first.start : data.lineCount);
        } else if (range) {
            editor.show(doc, range.start, range.end, caretLine);
        } else {
            editor.clear();
        }
    }

    // `rows` are those of the view the row was taken from: a range follows their order.
    function select(row, mode, rows = structure.rows) {
        if (!row || row.kind === "course")
            return;
        if (row.kind === "document" && !backend.trees[row.doc])
            return;
        if (row.kind === "part") {
            if (mode !== "toggle" && mode !== "range") {
                setSelection(row.doc, [row.id], row.id, true, row.part);
                return;
            }
            row = {doc: row.doc, id: row.id, kind: "slide"};
        }
        // The Cover row stands for the opening slide.
        if (row.kind === "cover")
            row = {doc: row.doc, id: row.target, kind: "slide"};
        if (mode === "toggle" && row.doc === doc && row.id !== "doc") {
            const ids = selection.includes(row.id) ? selection.filter(id => id !== row.id)
                : selection.filter(id => id !== "doc").concat([row.id]);
            if (ids.length)
                setSelection(row.doc, ids, ids.includes(row.id) ? row.id : ids[ids.length - 1]);
        } else if (mode === "range" && row.doc === doc && primary && primary !== "doc") {
            extend(row, rows);
        } else {
            setSelection(row.doc, [row.id], row.id);
        }
    }

    // From the first one chosen to `row`, in the order of the rows.
    function extend(row, rows) {
        // A section of the Overview also stands for its title slide.
        const from = rows.findIndex(item => item.doc === doc
            && (item.id === primary || item.kind === "section" && item.slide?.id === primary));
        const to = rows.findIndex(item => item.doc === doc && item.id === row.id);
        if (from < 0 || to < 0)
            return;
        // The Cover row stands for the opening slide, shown under it or not.
        const low = Math.min(from, to);
        const high = Math.max(from, to);
        // On the contact sheet, an open block going on past the range is not taken whole by it.
        const beyond = item => item.group && item.open && rows[high + 1]?.blocks?.includes(item.key)
            && item.id !== row.id && item.id !== primary;
        const ids = [].concat(...rows.slice(low, high + 1)
            .filter(item => item.doc === doc && !["document", "part"].includes(item.kind) && !beyond(item))
            .map(item => item.kind === "cover" ? item.target : item.id));
        part = -1;
        selection = ids.filter((id, at) => ids.indexOf(id) === at);
        lead = row.id;
        showSelection();
    }

    // --- Overview -------------------------------------------------------------------------------

    function setMode(mode) {
        if (!backend.course || mode === overviewMode)
            return;
        const focused = board.activeFocus || content.Window.activeFocusItem === null;
        modes = Object.assign({}, modes, {[backend.course.path]: mode});
        if (focused)
            Qt.callLater(focusTree);
    }

    // Which presentations Overview shows; nothing is written in them.
    function leaveOut(paths) {
        if (backend.course)
            leftOut = Object.assign({}, leftOut, {[backend.course.path]: paths});
    }

    function toggleDisplayed(path) {
        leaveOut(excluded.includes(path) ? excluded.filter(item => item !== path) : excluded.concat([path]));
    }

    function displayAll(all) {
        leaveOut(all ? [] : presentations.map(item => item.path));
    }

    function closeGroup(key, closed) {
        closedGroups = Object.assign({}, closedGroups, {[key]: closed});
        rebuildStructure();
    }

    function closeGroups(keys, closed) {
        const changed = Object.assign({}, closedGroups);
        for (const key of keys)
            changed[key] = closed;
        closedGroups = changed;
        rebuildStructure();
    }

    // Open the blocks down to what is selected.
    function openSelection() {
        const presentation = presentations.find(item => item.path === doc);
        if (!board.sheeted || !presentation)
            return;
        const keys = [];
        for (const row of Logic.sheet(backend.course, [presentation], backend.trees, {}))
            if (row.doc === doc && selection.includes(row.id))
                keys.push(...row.blocks ?? []);
        closeGroups(keys, false);
    }

    // The description of a block is written in the source, on the line after its opening comment.
    function describeBlock(path, id) {
        const node = backend.trees[path] ? Logic.find(backend.trees[path].tree, id) : null;
        if (node?.kind !== "block")
            return;
        const revision = backend.trees[path].rev;
        const generation = backend.course?.generation;
        const before = node.description;
        prompt.write("Description of " + Logic.label(node), before, value => {
            const now = backend.trees[path] ? Logic.find(backend.trees[path].tree, id) : null;
            // Ids are positions: the block may no longer be the one that was being described.
            if (now?.kind !== "block" || backend.trees[path]?.rev !== revision
                    || backend.course?.generation !== generation || now.description !== before)
                notify("Not described: the document changed meanwhile.", true);
            else if (value !== before)
                operate("describe", {doc: path, ids: [id], target: id, value});
        });
    }

    function editDuration(path, id) {
        const data = backend.trees[path];
        const node = data && Logic.find(data.tree, id);
        if (node?.kind !== "block")
            return;
        const generation = backend.course?.generation;
        prompt.ask("Planned duration · " + Logic.label(node) + " (e.g. 1:30, or empty)",
            node.duration == null ? "" : Logic.clock(node.duration), value => {
                if (backend.course?.generation !== generation || backend.trees[path]?.rev !== data.rev)
                    notify("The document changed meanwhile: select again.", true);
                else if (node.durationProblem || value !== (node.duration == null ? "" : Logic.clock(node.duration)))
                    operate("duration", {doc: path, ids: [id], target: id, value, rev: data.rev});
            }, true);
    }

    // What the keyboard and the thumbnails follow: the tree, or the Overview when it is shown.
    readonly property var structure: overview ? board : tree

    function rebuildStructure() {
        tree.rebuild();
        if (overview)
            board.rebuild();
    }

    function revealSelection() {
        tree.reveal();
        if (overview)
            board.reveal();
    }

    function toggle(row) {
        if (row.group) {
            closeGroup(row.key, row.open);
            return;
        }
        expanded = Object.assign({}, expanded, {[row.key]: !row.open});
        rebuildStructure();
    }

    function foldAll(keys, fold) {
        const changed = Object.assign({}, expanded);
        for (const key of keys)
            changed[key] = !fold;
        expanded = changed;
        rebuildStructure();
    }

    // A selection of several is followed by what its nodes are, their ids being positions. Typing
    // here that adds or removes nothing keeps the ids, whose content has changed.
    function followSelection(path) {
        const before = backend.before[path];
        const data = backend.trees[path];
        if (path !== doc || selection.length < 2 || !before
                || editor.inFlight && Logic.shape(before) === Logic.shape(data.tree))
            return;
        const ids = Logic.remap(before, data.tree, selection);
        selection = ids.length ? ids : ["doc"];
        primary = Logic.remap(before, data.tree, [primary])[0] ?? selection[0];
        lead = primary;
    }

    function treeChanged(path) {
        followPreview(path);
        followSelection(path);
        rebuildStructure();
        const data = backend.trees[path];
        if (pendingSelect && pendingSelect.doc === path) {
            const wanted = pendingSelect;
            pendingSelect = null;
            resume(wanted);
            // Nothing is written before the previous session has been taken up again.
            restored = true;
        } else if (path === doc && primary !== "doc" && primary !== "title" && editor.doc === path) {
            // Node ids are positions. While typing, follow the edited lines; after a change made
            // elsewhere, follow the slide itself.
            const before = backend.before[path];
            if (selection.length === 1 && Logic.find(before, primary)?.kind === "block") {
                const found = Logic.remap(before, data.tree, [primary])[0] ?? primary;
                if (Logic.find(data.tree, found)?.kind === "block" && found !== primary) {
                    selection = [found];
                    primary = found;
                    lead = found;
                    rebuildStructure();
                }
                return;
            }
            const same = !editor.inFlight && followed
                ? Logic.slidesOf(data.tree).find(item => item.hash === followed) : null;
            const current = Logic.find(data.tree, primary);
            const moved = same && !(current && (current.hash === followed || current.kind !== "slide"));
            // Lines added above it, in the front matter for instance, leave the slide where it is.
            const atLine = Logic.atLine(data.tree, editor.startLine);
            const previous = Logic.find(before, primary);
            const node = moved ? same : same && current?.hash === followed ? current
                : previous?.kind === "slide" && atLine?.kind !== "slide"
                    ? Logic.closestSlide(data.tree, previous.start) ?? atLine : atLine;
            if (node && selection.length < 2) {
                selection = [node.id];
                primary = node.id;
                const slide = selectionSlide(node.id);
                followed = slide?.hash ?? "";
                if (slide && previewTarget?.doc === path)
                    setPreview(path, slide, part);
                rebuildStructure();
            }
        }
    }

    // After an operation: branches that were folded stay so under their new keys, and what is now
    // selected is brought out of the folded ones.
    function unfoldFor(path, ids) {
        const data = backend.trees[path];
        if (!data)
            return;
        const keys = Logic.foldKeys(backend.course, path, backend.trees);
        const changed = Object.assign({}, expanded);
        for (const id in keys) {
            if (folded.includes(Logic.mark(Logic.find(data.tree, id))))
                changed[keys[id]] = false;
        }
        for (const selected of ids) {
            for (const id of Logic.ancestors(data.tree, selected)) {
                if (keys[id])
                    changed[keys[id]] = true;
            }
        }
        folded = [];
        expanded = changed;
    }

    function focusEditor() {
        overview = false;
        if (workMaximized === "upper")
            workMaximized = "";
        editor.focusEditor();
    }

    // --- Panes ----------------------------------------------------------------------------------

    // The pane takes its column, or gives it back.
    function maximizePane(name) {
        if (name === "preview" && overview) {
            overviewMaximized = overviewMaximized ? "" : "upper";
            return;
        }
        if (name === "dock") {
            dockMaximized = !dockMaximized;
            if (dockMaximized)
                dockOpen = true;
            return;
        }
        const side = name === "preview" ? "upper" : "lower";
        workMaximized = workMaximized === side ? "" : side;
    }

    function openEditorMenu(anchor, point) {
        const subject = window.selectedName;
        editorMenu.entries = [
            {text: workMaximized === "lower" ? "Restore split" : "Maximize editor", run: () => maximizePane("editor")},
            {separator: true},
            {text: "Find and replace", shortcut: "Ctrl+F", run: () => editor.openSearch()},
            ...(editor.folding.available && editor.foldables.length ? [{
                text: editor.allFolded ? "Unfold all code" : "Fold all code",
                run: () => editor.folding.all(editor.foldables, !editor.allFolded)
            }] : []),
            ...(subject?.editable ? [{
                text: "Rename", run: () => prompt.ask("Name", subject.value, value => {
                    if (value !== subject.value)
                        window.renameNode(subject, value);
                }, true, editor.textField)
            }] : [])
        ];
        editorMenu.openAt(anchor, point.x, point.y);
    }

    // --- Dock -----------------------------------------------------------------------------------

    // Brings the dock into view, unfolded.
    function showDock() {
        if (overview) {
            overviewAssistantOpen = true;
            return;
        }
        toolsOpen = true;
        dockOpen = true;
    }

    function toggleDock() {
        if (overview) {
            overviewAssistantOpen = !overviewAssistantOpen;
            if (overviewAssistantOpen)
                Qt.callLater(dock.focusActive);
            return;
        }
        if (!toolsOpen || !dockOpen) {
            showDock();
            Qt.callLater(dock.focusActive);
        } else {
            dockOpen = false;
            dockMaximized = false;
        }
    }

    function showRenderLog() {
        diagnosticsKind = "log";
        diagnostics.open();
    }

    function focusTree() {
        structure.focusTree();
    }

    // Ask for the thumbnails on screen. Each request replaces the one before: what has scrolled out
    // of sight is no longer captured. `refresh` has the presentations in view rendered again.
    property bool refreshPreviews: false
    function prioritize(refresh) {
        if (refresh)
            refreshPreviews = true;
        if (!previewRequest.running)
            previewRequest.start();
    }

    Timer {
        id: previewRequest
        interval: 80
        onTriggered: {
            const trace = Quickshell.env("QWB_THUMB_TRACE") === "1";
            const started = trace ? Date.now() : 0;
            const wanted = window.structure.previewed();
            // The slide shown and its neighbours come first, whatever the structure shows.
            const target = window.previewTarget;
            if (target) {
                const data = backend.trees[target.doc];
                const shown = [target.hash, ...[1, -1].map(direction => {
                    const id = window.neighbourSlide(direction);
                    return id === "title" ? "title" : Logic.find(data?.tree, id)?.hash;
                })].filter(Boolean);
                wanted[target.doc] = [...new Set(shown.concat(wanted[target.doc] ?? []))];
            }
            const first = target?.doc ?? window.doc;
            const paths = Object.keys(wanted).sort((a, b) => (b === first) - (a === first));
            backend.send("previews", {refresh: window.refreshPreviews, wanted: paths.map(path =>
                ({doc: path, hashes: wanted[path]}))});
            window.refreshPreviews = false;
            if (trace)
                console.info("qwb-thumb preview-priority", Date.now(), Date.now() - started, paths.length);
        }
    }

    function render() {
        if (doc)
            backend.send("render", {doc});
        prioritize();
    }

    // Runs the code cells of the presentation, this once: nothing is kept of the choice.
    function renderWithExecution() {
        if (!doc)
            return;
        const path = doc;
        editor.whenSaved(() => {
            backend.send("render", {doc: path, execute: true, rev: backend.trees[path]?.rev ?? ""});
            prioritize();
        }, "execute");
    }

    // --- Operations -----------------------------------------------------------------------------

    function operate(op, args) {
        // Fixed now: the selection may move on before the file is written.
        const source = args.doc || doc;
        const ids = (args.ids || selection).filter(id => id !== "doc" && id !== "title");
        const original = backend.trees[source];
        const rev = args.rev ?? original?.rev;
        const waitingForSource = args.rev === undefined && editor.doc === source
            && (editor.dirty || editor.inFlight);
        const dstRev = args.dstDoc ? backend.trees[args.dstDoc]?.rev : "";
        const generation = backend.course?.generation;
        // Unsaved typing goes first: structural edits work on the file.
        editor.whenSaved(() => {
            const data = backend.trees[source];
            if (!data || (!ids.length && !["new", "ungroup", "rename", "paste", "describe"].includes(op)))
                return;
            // Saving may have renumbered the nodes: what was asked would then reach others.
            const saved = editor.lastSave;
            const ownSave = waitingForSource && saved?.doc === source
                && saved.baseRev === rev && saved.rev === data.rev
                && Logic.sameStructureAfterTyping(original?.tree, data.tree);
            if (backend.course?.generation !== generation || (data.rev !== rev && !ownSave)
                    || (args.dstDoc && backend.trees[args.dstDoc]?.rev !== dstRev)) {
                notify("The document changed meanwhile: select again.", true);
                return;
            }
            const keys = Logic.foldKeys(backend.course, source, backend.trees);
            folded = Object.keys(keys).filter(id => expanded[keys[id]] === false)
                .map(id => Logic.mark(Logic.find(data.tree, id)));
            backend.send("op", Object.assign({op, doc: source}, args,
                {ids, rev: data.rev, dstRev, generation}));
        });
    }

    // --- Clipboard of the structure -------------------------------------------------------------

    function copy(cut) {
        const ids = selection.filter(id => id !== "doc" && id !== "title");
        if (!ids.length)
            return;
        const source = doc;
        const rev = backend.trees[source]?.rev;
        const generation = backend.course?.generation;
        editor.whenSaved(() => {
            const data = backend.trees[source];
            if (!data || data.rev !== rev || backend.course?.generation !== generation)
                notify("The document changed meanwhile: select again.", true);
            else
                backend.send("clip", {doc: source, ids, cut: !!cut, rev: data.rev});
        });
    }

    // Inside the selected block or section, else after the last selected node; on the document, at
    // its end.
    function paste(inside) {
        const data = backend.trees[doc];
        if (!data || !clipboard)
            return;
        const nodes = Logic.outermost(data.tree, selection);
        let target = "doc", where = "after";
        if (primary === "title" && data.tree.children.length) {
            target = data.tree.children[0].id;
            where = "before";
        } else if (nodes.length) {
            const last = nodes[nodes.length - 1];
            target = last.id;
            where = inside && ["block", "section"].includes(last.kind) ? "inside" : "after";
        }
        operate("paste", {ids: [], target, where});
    }

    function selectAll() {
        const data = backend.trees[doc];
        const ids = data ? data.tree.children.map(node => node.id) : [];
        if (ids.length)
            setSelection(doc, ids, ids[0]);
    }

    // Esc: give up a pending cut, then the multiple selection.
    function dismiss() {
        if (clipboard?.cut)
            backend.send("unclip");
        else if (selection.length > 1)
            setSelection(doc, [primary], primary);
    }

    // Move the selection before the previous neighbour or after the next one.
    function shift(direction) {
        const data = backend.trees[doc];
        if (!data || primary === "doc")
            return;
        let found = null;
        Logic.walk(data.tree, parent => {
            const at = parent.children.findIndex(node => selection.includes(node.id));
            if (at < 0 || found)
                return;
            const last = parent.children.reduce((result, node, index) =>
                selection.includes(node.id) ? index : result, at);
            const neighbour = parent.children[direction < 0 ? at - 1 : last + 1];
            found = {neighbour, parent};
        });
        // A slide leaving its section downwards goes under the title of the next one: after that
        // section, or after its own, is where it would join it at the end or not move at all.
        let next = found?.neighbour;
        for (let last = found?.parent; direction > 0 && !next && last?.kind === "section";) {
            const around = Logic.find(data.tree, Logic.ancestors(data.tree, last.id).pop());
            next = around.children[around.children.findIndex(node => node.id === last.id) + 1];
            last = around;
        }
        const slides = Logic.outermost(data.tree, selection).every(node => node.kind === "slide");
        if (next?.kind === "section" && direction > 0 && slides)
            operate("move", {target: next.children[0].id, where: "after"});
        else if (next)
            operate("move", {target: next.id, where: direction < 0 ? "before" : "after"});
        else if (found && found.parent.kind !== "document")
            operate("move", {target: found.parent.id, where: direction < 0 ? "before" : "after"});
    }

    function newSlide() {
        if (!doc)
            return;
        // en.qmd, CM1_en.qmd and en/index.qmd are written in English.
        operate("new", {target: primary,
            value: /[\/_-]en(\/|\.qmd$)/.test(doc) ? "New slide" : "Nouvelle slide"});
    }

    function group() {
        const path = doc;
        const ids = selection.slice();
        const rev = backend.trees[path]?.rev;
        const generation = backend.course?.generation;
        prompt.ask("Name of the block", "", name => {
            if (generation !== backend.course?.generation || rev !== backend.trees[path]?.rev)
                notify("The document changed meanwhile: select again.", true);
            else
                operate("group", {doc: path, ids, rev, value: name});
        });
    }

    // True when every selected slide is commented out: the menu then offers to restore them.
    readonly property bool selectionCommented: {
        const data = backend.trees[doc];
        const slides = [];
        for (const id of data ? selection : []) {
            const node = Logic.find(data.tree, id);
            if (node && node.kind === "slide")
                slides.push(node);
            else if (node && node.kind !== "document")
                Logic.walk(node, parent => slides.push(...parent.children.filter(child => child.kind === "slide")));
        }
        return slides.length > 0 && slides.every(slide => slide.commented);
    }

    function toggleHidden() {
        operate("hide", {});
    }

    function ungroup() {
        if (backend.trees[doc] && Logic.find(backend.trees[doc].tree, primary)?.description)
            notify("The description of the block went with it: Ctrl+Z brings both back.");
        operate("ungroup", {target: primary});
    }

    // What a node is called, for the fields that show and rename it.
    function nameSubject(path, id) {
        const data = backend.trees[path];
        const node = data && id !== "doc" ? Logic.find(data.tree, id) : null;
        if (!node)
            return {doc: path, id, editable: false, value: "",
                text: id === "title" ? "Title slide" : ""};
        const block = node.kind === "block";
        return {doc: path, id, rev: data.rev, generation: backend.course?.generation, editable: true, value: block ? node.title : node.name || node.title,
            text: Logic.label(node), untitled: !node.title && !node.name};
    }

    readonly property var selectedName: selection.length === 1 ? nameSubject(doc, primary) : null

    // A slide keeps its heading: its name is a comment of the source, removed when emptied.
    function renameNode(subject, value) {
        const now = nameSubject(subject.doc, subject.id);
        // Ids are positions: the node may no longer be the one that was being named.
        if (!now.editable || now.rev !== subject.rev || now.generation !== subject.generation) {
            notify("Not renamed: the document changed meanwhile.", true);
            return;
        }
        operate("rename", {doc: subject.doc, ids: [subject.id], target: subject.id, value});
    }

    function undo(redo) {
        const generation = backend.course?.generation;
        editor.whenSaved(() => backend.send("undo", {redo: !!redo, generation}));
    }

    // From the first slide, in a window; the layout and the selection stay as they are.
    property bool presenting: false

    function present() {
        if (!doc)
            return;
        const path = doc;
        editor.whenSaved(() => {
            presenting = true;
            backend.send("present", {doc: path});
        }, "present");
    }

    function openLive() {
        if (previewTarget)
            backend.send("live", {doc: previewTarget.doc, hash: previewTarget.hash, step: preview.step});
    }

    // --- Resources and assistant ----------------------------------------------------------------

    function dragResource(name, item, x, y) {
        const point = item.mapToItem(content, x, y);
        ghost.text = name;
        ghost.x = point.x + 12;
        ghost.y = point.y + 8;
        ghost.visible = true;
    }

    function dropResource(path, item, x, y) {
        ghost.visible = false;
        if (editor.visible)
            editor.dropResourceAt(item, x, y, path);
    }

    function insertResource(path) {
        focusEditor();
        editor.insertResource(path);
    }

    function cancelAssistantSaves(message) {
        const callbacks = Object.values(assistantSaveWaiters);
        assistantSaveWaiters = ({});
        for (const callback of callbacks)
            callback({error: message});
    }

    Connections {
        target: editor
        function onConflictChanged() {
            if (editor.conflict)
                window.cancelAssistantSaves("Resolve the editor conflict before asking the assistant.");
        }
        function onGoneChanged() {
            if (editor.gone)
                window.cancelAssistantSaves("The source document is no longer available.");
        }
        function onSaveFailedChanged() {
            if (editor.saveFailed)
                window.cancelAssistantSaves("The source could not be saved for the assistant.");
        }
    }

    function assistantNode(scope) {
        const tree = backend.trees[doc]?.tree;
        if (!tree)
            return null;
        let node = Logic.find(tree, primary);
        if (scope === "slide")
            return node?.kind === "slide" ? node : node ? Logic.slidesOf(node)[0] : null;
        const line = node?.start ?? -1;
        node = null;
        Logic.walk(tree, item => {
            if (item.kind === "block" && item.start <= line && line < item.end)
                node = item;
        });
        return node;
    }

    function assistantScopeAvailable(scope) {
        const data = backend.trees[doc];
        if (!data)
            return false;
        if (scope === "document")
            return true;
        if (scope === "selection")
            return (editor.doc === doc && editor.hasSelection()) || !!Logic.editorRange(data, selection, primary);
        return !!assistantNode(scope);
    }

    function assistantProjectContext(execution) {
        const current = backend.presentations.find(item => item.path === doc)?.contexts?.project
            ?? backend.courseContexts ?? backend.presentations[0]?.contexts?.project;
        if (!execution || current?.identity !== execution.identity)
            return null;
        const presentations = backend.presentations.filter(item => item.contexts?.project.identity === execution.identity);
        const outlines = [];
        let remaining = 12000;
        let truncated = false;
        for (const item of presentations) {
            const tree = backend.trees[item.path];
            const slides = tree ? Logic.slidesOf(tree.tree) : [];
            const outline = {path: item.path.slice(execution.logical.length + 1),
                title: (tree?.title || item.label).slice(0, 160),
                slides: slides.slice(0, 40).map(slide => Logic.label(slide).slice(0, 160))};
            const budget = Math.min(remaining, Math.floor(12000 / Math.max(1, presentations.length)) + 320);
            let size = encodeURIComponent(JSON.stringify(outline)).length;
            while (outline.slides.length && size > budget) {
                outline.slides.pop();
                size = encodeURIComponent(JSON.stringify(outline)).length;
            }
            truncated = truncated || outline.slides.length < slides.length;
            if (size > remaining) {
                truncated = true;
                break;
            }
            remaining -= size;
            outlines.push(outline);
        }
        return {scope: "Whole project", presentations: outlines, presentationCount: presentations.length, truncated};
    }

    function assistantContext(scope, reply, identity) {
        const path = doc;
        const generation = backend.course?.generation;
        if (editor.conflict || editor.gone) {
            reply(null);
            return;
        }
        const token = "assistant-source:" + (++assistantSourceToken);
        assistantSaveWaiters[token] = reply;
        editor.whenSaved(() => {
            if (!assistantSaveWaiters[token])
                return;
            delete assistantSaveWaiters[token];
            const context = backend.presentations.find(item => item.path === path)?.contexts?.project;
            if (doc !== path || generation !== backend.course?.generation
                    || (identity && context?.identity !== identity)) {
                reply(null);
                return;
            }
            const folder = documentFolder();
            const data = backend.trees[path];
            if (!data) {
                reply(null);
                return;
            }
            let range = Logic.editorRange(data, selection, primary);
            let title = selection.length > 1 ? selection.length + " selected items" : "Selection";
            const contiguous = selection.length < 2 || (range && selection.every(id => {
                const node = Logic.find(data.tree, id);
                return node && node.start >= range.start && node.start < range.end;
            }));
            if (scope === "selection" && editor.doc === doc && editor.hasSelection()) {
                const part = editor.selectedPart();
                const around = Logic.describedAround(data.tree, part.start, part.start + 1);
                reply(Object.assign(part, {doc, title: "Selected text", label: documentLabel(doc), blocks: around,
                    folder: documentFolder(), editable: true,
                    resources: resources.selected.map(path => path.slice(documentFolder().length + 1))}));
                return;
            }
            if (scope === "document") {
                range = {start: 0, end: data.lineCount};
                title = "Whole lecture";
            } else if (scope === "slide" || scope === "block") {
                const node = assistantNode(scope);
                range = node ? {start: node.start, end: node.textEnd} : null;
                title = node ? Logic.label(node) : "";
            }
            if (!range) {
                reply(null);
                return;
            }
            const named = resources.selected.map(item => item.slice(folder.length + 1));
            const about = Logic.describedAround(data.tree, range.start, range.end);
            pendingSources[token] = event => reply(event ? {doc: path, start: event.start, text: event.text,
                title, label: documentLabel(path), folder, resources: named, blocks: about,
                editable: scope !== "selection" || contiguous} : null);
            backend.send("source", {doc: path, start: range.start, end: range.end, token});
        });
    }

    // The assistant of the dock, asked about the text selected in the editor.
    function askAssistant() {
        showDock();
        if (!dock.panel(dock.assistant))
            dock.newAssistant();
        dock.show("assistant");
        const panel = dock.panel(dock.assistant);
        if (panel)
            panel.scope = "selection";
    }

    // `at` is the point of the scene the picker opens from.
    function pickColor(value, done, at) {
        colorDialog.ask(value, done, at);
    }

    function askName(title, value, done) {
        prompt.ask(title, value, done);
    }

    function review(proposal, done) {
        reviewer.open(proposal, done);
    }

    function handle(event) {
        editor.received(event);
        preview.received(event);
        // The parts have moved with what was typed: the caret is located again.
        if (event.type === "saved" || event.type === "tree")
            Qt.callLater(editor.reportCaret);
        if (["source", "assistantSourceFailed"].includes(event.type) && pendingSources[event.token]) {
            const done = pendingSources[event.token];
            delete pendingSources[event.token];
            done(event.type === "source" ? event : null);
        } else if (event.type === "extensionApplied") {
            notify(event.error || "Extension changes applied.", !!event.error);
        } else if (event.type === "saved" && event.token === -3) {
            notify(event.doc === doc ? "Changes applied."
                : "Changes applied to " + documentLabel(event.doc) + ".");
            showSelection();
        } else if (event.type === "unsaved" && event.token === -3) {
            notify("Not applied: " + event.message, true);
        } else if (event.type === "conflict" && event.token === -3) {
            notify("Not applied: these lines changed since the question was asked.", true);
        } else if (event.type === "selected" && (event.op === "rename" || event.op === "describe")) {
            // Renaming may end by selecting something else: only the lines shown are read again.
            if (event.doc === doc)
                setSelection(doc, selection, primary);
        } else if (event.type === "conflicts") {
            conflicts.ask(event.request, event.files, documentLabel(event.destination));
        } else if (event.type === "clipboard") {
            const data = backend.trees[event.doc];
            clipboard = data ? {doc: event.doc, cut: event.cut,
                marks: event.ids.map(id => Logic.mark(Logic.find(data.tree, id)))} : null;
            if (data) {
                systemClipboard.text = event.text;
                systemClipboard.selectAll();
                systemClipboard.copy();
                const count = event.ids.length;
                notify((event.cut ? "Cut: " : "Copied: ") + count + (count === 1 ? " item." : " items."));
            }
        } else if (event.type === "selected") {
            unfoldFor(event.doc, event.ids);
            if (event.doc !== doc) {
                expanded = Object.assign({}, expanded, {[event.doc]: true});
            }
            const ids = event.ids.length ? event.ids : [];
            const data = backend.trees[event.doc];
            if (ids.length) {
                setSelection(event.doc, ids, ids[0]);
                if (overview)
                    openSelection();
                revealSelection();
            } else if (data) {
                const node = Logic.atLine(data.tree, editor.startLine) ?? Logic.slidesOf(data.tree).pop();
                setSelection(event.doc, [node?.id ?? "doc"], node?.id ?? "doc");
            }
        } else if (event.type === "undone") {
            // The history is that of the project: say when a step changed what is not shown.
            if (!event.docs.includes(doc)) {
                const labels = event.docs.map(path => documentLabel(path)).filter(label => label);
                if (labels.length)
                    notify((event.redo ? "Redone in " : "Undone in ") + labels.join(", ") + ".");
            }
            const data = backend.trees[doc];
            if (data) {
                const selected = Logic.find(data.tree, primary);
                const node = selected?.kind === "block" ? selected
                    : primary === "doc" ? null : Logic.atLine(data.tree, editor.startLine);
                setSelection(doc, [node?.id ?? "doc"], node?.id ?? "doc", false);
                showSelection();
            }
        } else if (event.type === "recovery") {
            report("Recovery copies found at " + event.path
                + ". Compare them with the current files before retrying an interrupted operation.",
                "warning", "recovery:" + event.path);
        } else if (event.type === "external") {
            if (event.doc === doc) {
                if (!editor.dirty && !editor.inFlight)
                    showSelection();
                else
                    editor.flush();
                notify("Reloaded after a change made outside the application.");
            }
        } else if (event.type === "imported") {
            if (event.doc === doc)
                resources.reveal(event.paths);
        } else if (event.type === "render") {
            const key = "render:" + event.doc;
            if (event.state === "error") {
                report("Render failed (" + documentLabel(event.doc) + "): the last valid thumbnails are kept.",
                    "error", key);
            } else if (event.state === "ok") {
                forget(key);
                if (!event.exact)
                    report("Some rendered slides could not be matched to the source ("
                        + documentLabel(event.doc) + ").", "warning", key);
            }
        } else if (event.type === "present") {
            presenting = event.state === "waiting";
            if (event.state === "waiting")
                notify("Rendering before the presentation…");
            else if (event.state === "failed")
                notify(event.message, true);
        } else if (event.type === "error") {
            presenting = false;
            notify(event.message, true);
        } else if (event.type === "notice") {
            notify(event.message);
        }
    }

    AIService { id: assistantService }

    TextEdit {
        id: systemClipboard
        visible: false
    }

    Shortcut {
        sequences: ["Ctrl+`", "Ctrl+J"]
        enabled: !folderPicker.active
        onActivated: window.toggleDock()
    }
    Shortcut {
        sequence: "Ctrl+Shift+O"
        enabled: !folderPicker.active
        onActivated: window.overview = !window.overview
    }
    Shortcut {
        sequence: "Ctrl+O"
        enabled: !folderPicker.active
        onActivated: window.pickFolder()
    }
    Shortcut {
        sequence: "F5"
        enabled: !folderPicker.active
        onActivated: {
            window.render();
            window.prioritize(true);
        }
    }

    Shortcut {
        sequence: "Ctrl+F5"
        enabled: !folderPicker.active && window.doc !== ""
        onActivated: window.renderWithExecution()
    }

    // --- Interface ------------------------------------------------------------------------------

    Controls.Control {
        id: content
        objectName: "surface"
        anchors.fill: parent
        background: Rectangle { color: Shared.Config.surfacePanel }
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.interfaceFontSize
        palette.window: Shared.Config.surfacePanel
        palette.windowText: Shared.Config.text
        palette.base: Shared.Config.surfaceRaised
        palette.alternateBase: Shared.Config.rowAlternate
        palette.text: Shared.Config.text
        palette.button: Shared.Config.surfaceControl
        palette.buttonText: Shared.Config.text
        palette.highlight: Shared.Config.accentSurface
        palette.highlightedText: Shared.Config.textPrimary
        palette.placeholderText: Shared.Config.textMuted
        palette.mid: Shared.Config.scrollbarThumb
        palette.dark: Shared.Config.scrollbarPressed
        focus: true
        // Undo and redo from any pane. A text field or a terminal keeps these keys for itself.
        Keys.onPressed: event => {
            // Qt leaves Ctrl+Y to whoever wants it, text fields included: theirs is not the deck's.
            const typing = content.Window.activeFocusItem?.cursorPosition !== undefined;
            event.accepted = (event.modifiers & Qt.ControlModifier)
                && (event.key === Qt.Key_Z || event.key === Qt.Key_Y && !typing)
                && !folderPicker.active && !reviewer.visible && !prompt.visible && !conflicts.visible;
            if (event.accepted)
                window.undo(event.key === Qt.Key_Y || event.modifiers & Qt.ShiftModifier);
        }

        // The toolbar is the header of the window.
        Rectangle {
            objectName: "mainBarSurface"
            width: parent.width
            height: columns.y - Shared.Config.borderWidth
            color: Shared.Config.surface
        }

        Shared.ActionMenu { id: editorMenu; parent: content }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            // The switch is placed on the middle of the window, whatever the two sides hold.
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: modeSwitch.height + 12

                RowLayout {
                    x: 6
                    width: modeSwitch.x - x - Shared.Config.controlSpacing
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Shared.Config.compactSpacing

                    // The working folder, by its parent and itself: many are named alike.
                    Shared.PopupActionButton {
                        id: courseButton
                        objectName: "folderButton"
                        compact: true
                        quiet: true
                        buttonColor: folderPicker.active ? Shared.Config.surfaceHover : "transparent"
                        implicitWidth: folder.implicitWidth + 2 * Shared.Config.controlSpacing
                        // In a narrow window it shortens rather than reach the middle of the bar.
                        Layout.fillWidth: true
                        Layout.minimumWidth: (presentationButton.visible ? 3 : 4) * Shared.Config.controlHeight
                        Layout.maximumWidth: implicitWidth
                        Accessible.name: window.projectName || "Choose the working folder (Ctrl+O)"
                        Accessible.description: backend.course ? backend.course.path + "\nCtrl+O" : ""
                        onClicked: window.pickFolder()
                        contentItem: RowLayout {
                            id: folder
                            spacing: Shared.Config.compactSpacing
                            Shared.Caption {
                                text: "\ueaf7"
                                font.family: Shared.Config.iconFontFamily
                                font.pixelSize: Shared.Config.iconSize
                            }
                            Shared.Caption {
                                objectName: "folderLabel"
                                Layout.fillWidth: true
                                Layout.maximumWidth: 360
                                text: window.projectName || "Open folder"
                                font.bold: true
                                // Without a title, the folder itself stays readable.
                                elide: backend.courseTitle ? Text.ElideRight : Text.ElideLeft
                            }
                            Shared.Caption {
                                text: "\ueab4"
                                font.family: Shared.Config.iconFontFamily
                                color: Shared.Config.textSecondary
                            }
                        }
                    }
                    Shared.Caption {
                        visible: presentationButton.visible
                        text: "/"
                        color: Shared.Config.textMuted
                    }
                    // Only a project holding several presentations has one to choose.
                    Shared.PopupActionButton {
                        id: presentationButton
                        objectName: "presentationButton"
                        visible: window.presentations.length > 1
                        compact: true
                        quiet: true
                        buttonColor: presentationMenu.opened ? Shared.Config.surfaceHover : "transparent"
                        implicitWidth: chosen.implicitWidth + 2 * Shared.Config.controlSpacing
                        Layout.fillWidth: true
                        Layout.minimumWidth: 2 * Shared.Config.controlHeight
                        Layout.maximumWidth: implicitWidth
                        Accessible.name: "Presentation"
                        onClicked: presentationMenu.visible ? presentationMenu.close() : presentationMenu.open()
                        contentItem: RowLayout {
                            id: chosen
                            spacing: Shared.Config.compactSpacing
                            Shared.Caption {
                                objectName: "presentationGlyph"
                                text: "\udb81\udc28"
                                font.family: Shared.Config.iconFontFamily
                                font.pixelSize: Shared.Config.iconSize
                            }
                            Shared.Caption {
                                objectName: "presentationName"
                                Layout.fillWidth: true
                                Layout.maximumWidth: 240
                                text: window.shortNames[window.doc] ?? ""
                                font.bold: true
                            }
                            Shared.Caption {
                                text: "\ueab4"
                                font.family: Shared.Config.iconFontFamily
                                color: Shared.Config.textSecondary
                            }
                        }
                    }
                    // What the application has to say for a few seconds, else the only presentation.
                    Shared.Caption {
                        objectName: "notice"
                        Layout.fillWidth: true
                        // It takes what the folder leaves, a message keeping room to be read.
                        Layout.preferredWidth: 0
                        Layout.minimumWidth: window.statusNotice ? 5 * Shared.Config.controlHeight
                            : 2 * Shared.Config.controlHeight
                        Layout.leftMargin: Shared.Config.compactSpacing
                        // The selector, when shown, already names the presentation.
                        text: window.statusNotice || (presentationButton.visible || !window.doc ? ""
                            : window.documentTitle(window.doc))
                        color: Shared.Config.textSecondary
                    }
                }
                ModeSwitch {
                    id: modeSwitch
                    objectName: "modeSwitch"
                    anchors.centerIn: parent
                    overview: window.overview
                    onModeChosen: overview => window.overview = overview
                }
                RowLayout {
                    objectName: "windowActions"
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Shared.Config.compactSpacing

                    Shared.PopupActionButton {
                        id: diagnosticsButton
                        objectName: "diagnosticsButton"
                        compact: true
                        quiet: true
                        glyph: "\uea6c"
                        Accessible.name: "Diagnostics"
                        Accessible.description: diagnostics.summary
                        buttonColor: diagnostics.visible ? Shared.Config.surfaceControl : "transparent"
                        onClicked: diagnostics.visible ? diagnostics.close() : diagnostics.open()

                        Rectangle {
                            objectName: "diagnosticsIndicator"
                            visible: diagnostics.indicatorColor.a > 0
                            x: parent.width - width - Shared.Config.borderWidth
                            y: Shared.Config.borderWidth
                            width: Shared.Config.statusDotSize + 2 * Shared.Config.borderWidth
                            height: width
                            radius: width / 2
                            color: diagnostics.indicatorColor
                        }
                        readonly property Diagnostics panel: Diagnostics {
                            id: diagnostics
                            parent: diagnosticsButton
                            x: diagnosticsButton.width - width
                            y: diagnosticsButton.height + Shared.Config.controlSpacing
                            width: Math.min(Shared.Config.diagnosticsPopupWidth,
                                content.width - 2 * Shared.Config.controlSpacing)
                            height: Math.min(Shared.Config.diagnosticsPopupHeight,
                                content.height - Shared.Config.tabHeight - 2 * Shared.Config.controlSpacing)
                            app: window
                            backend: backend
                            onCopyRequested: text => {
                                systemClipboard.text = text;
                                systemClipboard.selectAll();
                                systemClipboard.copy();
                            }
                        }
                    }
                    Shared.PopupActionButton {
                        compact: true
                        quiet: true
                        visible: !window.overview
                        glyph: "\uebf3"
                        Accessible.name: "Structure"
                        onClicked: window.structureOpen = !window.structureOpen
                    }
                    Shared.PopupActionButton {
                        compact: true
                        quiet: true
                        glyph: "\uebf4"
                        Accessible.name: window.overview ? "Assistant" : "Tools"
                        onClicked: {
                            if (window.overview)
                                window.toggleDock();
                            else
                                window.toolsOpen = !window.toolsOpen;
                        }
                    }
                    Shared.Separator {
                        implicitWidth: Shared.Config.borderWidth
                        implicitHeight: Shared.Config.controlHeight - 8
                    }
                    // The presentation itself.
                    Shared.PopupActionButton {
                        compact: true
                        quiet: true
                        glyph: "\udb81\udc0d"
                        enabled: window.doc !== ""
                        Accessible.name: "Present from the first slide"
                        onClicked: window.present()
                    }
                }
            }

            Shared.Separator { Layout.fillWidth: true }

            Item {
                id: columns
                Layout.fillWidth: true
                Layout.fillHeight: true

                readonly property int structureMinimum: 200
                readonly property int workMinimum: 280
                readonly property int toolsMinimum: 220
                readonly property int splitterWidth: Shared.Config.splitterSize

                // Widths kept from a larger window must leave the other columns usable.
                function structureFit(wanted) {
                    const reserved = Math.round((toolsMinimum + splitterWidth) * toolsDivider.panelProgress);
                    return Math.max(structureMinimum, Math.min(wanted, width - workMinimum - splitterWidth - reserved));
                }
                function toolsFit(wanted, available = width, reserved = workX) {
                    return Math.max(toolsMinimum, Math.min(wanted, available - workMinimum - splitterWidth - reserved));
                }
                readonly property real structureWidth: Math.round(structureFit(width * window.structureShare))
                readonly property real toolsWidth: Math.round(toolsFit(width * window.toolsShare))
                readonly property real workX: window.overview ? 0 : structureDivider.extent
                readonly property real workWidth: window.overview ? width : width - workX - toolsDivider.extent

                // The left column: the active presentation to edit.
                Item {
                    width: structureDivider.revealedWidth
                    height: parent.height
                    visible: !window.overview && (structureDivider.panelOpen || width > 0)
                    clip: true

                    StructurePane {
                        id: tree
                        width: columns.structureWidth
                        height: parent.height
                        backend: backend
                        app: window
                        thumbWidth: Math.max(96, Math.min(176, width * 0.3))
                    }
                }
                Splitter {
                    id: structureDivider
                    objectName: "structureSplitter"
                    animatePanel: window.restored
                    panelOpen: window.structureOpen
                    panelWidth: columns.structureWidth
                    visible: !window.overview && width > 0
                    x: revealedWidth
                    height: parent.height
                    onMoved: delta => window.structureShare
                        = columns.structureFit(columns.structureWidth + delta) / columns.width
                }

                // In the centre, the slide over the editor or over the Overview.
                SplitColumn {
                    id: work
                    x: columns.workX + 4
                    y: 4
                    width: columns.workWidth - 8
                    height: parent.height - 8
                    name: "workSplitter"
                    contextEnabled: !window.overview
                    onContextRequested: (anchor, point) => window.openEditorMenu(anchor, point)
                    upper: above
                    lower: below
                    maximized: window.overview ? window.overviewMaximized : window.workMaximized
                    share: window.overview ? window.overviewShare : window.editorShare
                    // In Editor the slide takes the whole width, the editor keeping at least half.
                    preferred: window.overview ? height * 0.55
                        : height - Math.min(preview.heightFor(width), height * 0.5)
                    onShareChosen: share => {
                        if (window.overview)
                            window.overviewShare = share;
                        else
                            window.editorShare = share;
                    }

                    Rectangle {
                        objectName: "workSurface"
                        z: -1
                        anchors.fill: parent
                        anchors.margins: -Shared.Config.compactSpacing
                        color: Shared.Config.surfaceWork
                    }
                    Item {
                        id: below
                        EditorPane {
                            id: editor
                            visible: !window.overview
                            anchors.fill: parent
                            backend: backend
                            app: window
                        }
                        StructurePane {
                            id: board
                            objectName: "overview"
                            visible: window.overview
                            anchors.fill: parent
                            backend: backend
                            app: window
                            overview: true
                        }
                    }
                    Item {
                        id: above
                        readonly property bool assistantShown: window.overview
                            && (assistantDivider.panelOpen || assistantDivider.revealedWidth > 0)
                        readonly property real assistantWidth: Math.round(
                            columns.toolsFit(width * window.overviewAssistantShare, width, 0))

                        PreviewPane {
                            id: preview
                            width: parent.width - (window.overview ? assistantDivider.extent : 0)
                            height: parent.height
                            maximized: (window.overview ? window.overviewMaximized : window.workMaximized) === "upper"
                            detail: slide ? window.shortNames[slide.doc] ?? window.documentTitle(slide.doc) : ""
                            backend: backend
                            app: window
                            slide: window.previewTarget
                            part: window.previewPart
                        }

                        Splitter {
                            id: assistantDivider
                            objectName: "overviewAssistantSplitter"
                            animatePanel: window.restored
                            panelOpen: window.overviewAssistantOpen
                            panelWidth: above.assistantWidth
                            visible: window.overview && width > 0
                            x: preview.width
                            height: parent.height
                            onMoved: delta => window.overviewAssistantShare
                                = columns.toolsFit(above.assistantWidth - delta, above.width, 0) / above.width
                        }
                        Item {
                            anchors.right: parent.right
                            visible: above.assistantShown
                            width: assistantDivider.revealedWidth
                            height: parent.height
                            clip: true

                            Rectangle {
                                id: overviewAssistant
                                objectName: "overviewAssistantSurface"
                                anchors.right: parent.right
                                width: above.assistantWidth
                                height: parent.height
                                color: Shared.Config.surfacePanel
                            }
                        }
                    }
                }

                Splitter {
                    id: toolsDivider
                    objectName: "toolsSplitter"
                    animatePanel: window.restored
                    panelOpen: window.toolsOpen
                    panelWidth: columns.toolsWidth
                    visible: !window.overview && width > 0
                    x: columns.width - extent
                    height: parent.height
                    onMoved: delta => window.toolsShare
                        = columns.toolsFit(columns.toolsWidth - delta) / columns.width
                }
                // Resources over the dock of assistants and terminals.
                Item {
                    anchors.right: parent.right
                    visible: !window.overview && (toolsDivider.panelOpen || width > 0)
                    width: toolsDivider.revealedWidth
                    height: parent.height
                    clip: true

                    Item {
                        anchors.right: parent.right
                        anchors.rightMargin: 4
                        y: 4
                        width: columns.toolsWidth - 8
                        height: parent.height - 8

                        Rectangle {
                            objectName: "toolsSurface"
                            z: -1
                            anchors.fill: parent
                            anchors.margins: -Shared.Config.compactSpacing
                            color: Shared.Config.surfacePanel
                        }

                        SplitColumn {
                            id: tools
                            width: parent.width
                            height: parent.height
                            name: "toolsColumnSplitter"
                            upper: resources
                            lower: editorDock
                            lowerHeader: dock.headerHeight
                            lowerOpen: window.dockOpen
                            maximized: window.dockMaximized ? "lower" : ""
                            share: window.dockShare
                            preferred: height * 0.6
                            onShareChosen: share => window.dockShare = share

                            ResourcePane {
                                id: resources
                                split: window.resourceBrowserShare
                                onSplitMoved: share => window.resourceBrowserShare = share
                                backend: backend
                                app: window
                            }
                            Item { id: editorDock }
                        }
                    }
                }

                Dock {
                    id: dock
                    parent: window.overview ? overviewAssistant : editorDock
                    anchors.fill: parent
                    app: window
                    backend: backend
                    service: assistantService
                    overlay: content
                    foldedHeight: tools.unfolded
                    overviewOpen: above.assistantShown
                }
            }
        }

        Rectangle {
            id: ghost
            property alias text: ghostText.text
            visible: false
            width: ghostText.implicitWidth + 16
            height: 24
            color: Shared.Config.surfaceControl
            border.color: Shared.Config.accent
            Shared.Caption {
                id: ghostText
                anchors.centerIn: parent
            }
        }

        Column {
            visible: !backend.course
            anchors.centerIn: parent
            spacing: 12

            Shared.Caption {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "No working folder"
                color: Shared.Config.textSecondary
            }
            Shared.PopupActionButton {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Open folder"
                primary: true
                onClicked: window.pickFolder()
            }
        }

        Shared.ActionMenu {
            id: presentationMenu
            parent: presentationButton
            y: presentationButton.height
            closePolicy: Controls.Popup.CloseOnEscape | Controls.Popup.CloseOnPressOutsideParent
            selectionMenu: true
            implicitWidth: Math.min(440, content.width, preferredEntriesWidth)
            height: Math.min(implicitHeight, content.height)
            // The short name is only added to tell apart presentations titled alike.
            readonly property var titles: window.presentations.map(item => window.documentTitle(item.path))
            entries: window.presentations.map((item, at) => ({text: titles[at],
                shortcut: titles.indexOf(titles[at]) === titles.lastIndexOf(titles[at]) ? ""
                    : window.shortNames[item.path] ?? "",
                glyph: item.path === window.doc ? "\ueab2" : " ",
                selected: item.path === window.doc,
                run: () => window.switchPresentation(item.path)}))
        }

        ColorDialog {
            id: colorDialog
            objectName: "colorDialog"
            anchors.fill: parent
        }

        PromptDialog {
            id: prompt
            anchors.fill: parent
        }

        ConflictDialog {
            id: conflicts
            objectName: "conflictDialog"
            anchors.fill: parent
            onChosen: request => editor.whenSaved(() => backend.send("op", request))
            onCancelled: {
                window.notify("Nothing was changed.");
                window.focusTree();
            }
        }

        ReviewDialog {
            id: reviewer
            anchors.fill: parent
            onApplied: proposal => {
                if (proposal.extensionPlan) {
                    backend.send("extension_apply_plan", {identity: proposal.identity, plan: proposal.extensionPlan});
                } else if (proposal.extension) {
                    backend.send("extension_apply", {identity: proposal.identity, name: proposal.name,
                        base: proposal.base, text: proposal.text, fileIdentity: proposal.fileIdentity,
                        gitRoot: proposal.gitRoot});
                } else {
                    editor.whenSaved(() => backend.send("edit", {doc: proposal.doc,
                        start: proposal.start, base: proposal.base, text: proposal.text, token: -3, whole: true}));
                }
            }
        }

        // A new browser at each opening, over a window that takes no input meanwhile.
        Loader {
            id: folderPicker
            objectName: "folderPicker"
            property string start: ""
            property Item previousFocus: null
            anchors.fill: parent
            active: false
            sourceComponent: Rectangle {
                color: Shared.Config.modalScrim
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.AllButtons
                    hoverEnabled: true
                    onWheel: wheel => wheel.accepted = true
                    onClicked: mouse => {
                        if (mouse.button === Qt.LeftButton
                                && !pickerFrame.contains(mapToItem(pickerFrame, mouse.x, mouse.y)))
                            window.closePicker();
                    }
                }
                Rectangle {
                    id: pickerFrame
                    anchors.centerIn: parent
                    width: Math.min(820, parent.width - 40)
                    height: Math.min(560, parent.height - 40)
                    color: Shared.Config.surfaceRaised
                    border.color: Shared.Config.border
                    DirectoryPicker {
                        anchors.fill: parent
                        anchors.margins: Shared.Config.controlSpacing
                        service: files
                        start: folderPicker.start
                        onAccepted: directory => {
                            window.closePicker();
                            window.openFolder(directory);
                        }
                        onCanceled: window.closePicker()
                    }
                }
            }
        }
    }
}
