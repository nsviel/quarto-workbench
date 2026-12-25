pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "../core/ui" as Shared
import "../core/ai"
import "../core/files"
import "../core/paths"
import "../modules/files"
import "Logic.js" as Logic

FloatingWindow {
    id: window

    title: "Quarto Workbench"
    color: Shared.Config.surface
    implicitWidth: 1500
    implicitHeight: 900
    minimumSize: Qt.size(720, 480)

    // Selection
    property string doc: ""
    property var selection: []
    property string primary: ""
    property var expanded: ({})
    // Layout
    property bool structureOpen: true
    property bool overview: false
    property bool dockOpen: true
    property bool dockMaximized: false
    property real dockHeight: 340
    property string dockKind: "assistant"
    property bool resourcesOpen: true
    property bool previewOpen: true
    // Shares of the window width; the representation column takes what the two others leave.
    property real structureShare: 0.2
    property real implementationShare: 0.37
    property real resourceShare: 0      // of its column; 0: what the slide leaves
    property real resourceSplit: 0.45
    property bool executeCode: false

    // Content of the selected slide, to find it again when lines move under it.
    property string followed: ""
    // The part of the selected slide that is shown, -1 for the slide as a whole.
    property int part: -1
    readonly property int currentPart: part < (slideOf(primary)?.parts?.length ?? 0) ? part : -1
    property var saved: ({})
    property string statusNotice: ""
    property bool statusFailed: false
    property var pendingSelect: null
    property var pendingSource: null
    property var closing: false

    // --- Persistence ----------------------------------------------------------------------------

    readonly property var persisted: ({
        // Without an open folder, what was last worked on is kept as it is.
        course: backend.course?.path ?? saved.course ?? "",
        doc: backend.course ? doc : saved.doc ?? "",
        primary: backend.course ? primary : saved.primary ?? "",
        hash: backend.course ? slideOf(primary)?.hash ?? "" : saved.hash ?? "",
        expanded, structureOpen, structureShare, implementationShare, resourceShare,
        resourceSplit,
        resourcesOpen, previewOpen, dockOpen, dockMaximized, dockHeight, dockKind, executeCode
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
        Shared.Config.layered = true;
        try {
            saved = JSON.parse(stateFile.text() || "{}") || {};
        } catch (_) {
            saved = {};
        }
        for (const name of ["structureOpen", "structureShare",
                "implementationShare", "resourceShare", "resourceSplit", "resourcesOpen", "previewOpen", "dockOpen", "dockMaximized", "dockHeight",
                "dockKind", "executeCode", "expanded"])
            if (saved[name] !== undefined)
                window[name] = saved[name];
    }

    onVisibleChanged: if (!visible) {
        closing = true;
        if (restored)
            stateFile.setText(JSON.stringify(persisted));
        editor.whenSaved(() => Qt.quit(), "quit");
        quitFallback.start();
    }
    Timer {
        id: quitFallback
        interval: 1500
        onTriggered: Qt.quit()
    }

    // --- Working folder --------------------------------------------------------------------------

    // Only a folder chosen here or given on the command line is ever opened.
    function openFolder(path) {
        editor.whenSaved(() => backend.send("open", {course: path}), "open");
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
        onReady: {
            const wanted = Quickshell.env("QWB_COURSE") || window.saved.course || "";
            if (wanted)
                send("open", {course: wanted});
            else
                window.restored = true;
        }
        onCourseOpened: {
            const resume = window.saved.course === course.path
                && documents.some(item => item.path === window.saved.doc);
            window.doc = "";
            window.selection = [];
            window.primary = "";
            editor.clear();
            const first = resume ? window.saved.doc : documents[0]?.path ?? "";
            if (first) {
                window.expanded = Object.assign({}, window.expanded, {[first]: true});
                window.pendingSelect = {doc: first, id: resume ? window.saved.primary : "",
                    hash: resume ? window.saved.hash : ""};
            }
            if (!first)
                window.notify("No .qmd file in this folder.", true);
            // A folder just chosen is kept at once; a resumed one after its selection is back.
            if (!resume) {
                window.restored = true;
                saveState.restart();
            }
        }
        onTreeUpdated: path => window.treeChanged(path)
        onLost: {
            editor.lost();
            window.presenting = false;
        }
        onRestarted: {
            if (!course)
                return;
            // Taken up where it was, then the text not yet written is saved.
            window.saved = JSON.parse(JSON.stringify(window.persisted));
            send("open", {course: course.path});
            editor.flush();
            window.notify("The backend was restarted; the undo history is lost.", true);
        }
        onMessage: event => window.handle(event)
    }

    function slideOf(id) {
        const data = backend.trees[doc];
        if (!data)
            return null;
        if (id === "title")
            return {hash: "title"};
        const node = Logic.find(data.tree, id);
        if (!node)
            return null;
        return node.kind === "slide" ? node : Logic.slidesOf(node)[0] ?? null;
    }

    readonly property var currentSlide: {
        const node = slideOf(primary);
        return node ? {doc, hash: node.hash} : null;
    }

    // Typing not yet written: what is rendered is behind it.
    readonly property bool sourcePending: editor.dirty || editor.inFlight

    // The slide before (-1) or after (1) the one shown, in the order of the document; "" at an end.
    function neighbourSlide(direction) {
        const data = backend.trees[doc];
        if (!data)
            return "";
        const ids = (data.hasTitle ? ["title"] : []).concat(Logic.slidesOf(data.tree).map(node => node.id));
        const at = ids.indexOf(primary === "title" ? "title" : slideOf(primary)?.id);
        return at < 0 ? "" : ids[at + direction] ?? "";
    }

    function showSlide(id) {
        setSelection(doc, [id], id);
        tree.reveal();
    }

    // ← and → over a slide, from the structure as from Slide. A panel out of sight has no states
    // to show: the neighbouring slide comes at once.
    function browse(direction) {
        if (preview.visible && preview.open) {
            preview.go(direction);
            return;
        }
        const id = neighbourSlide(direction);
        if (id)
            showSlide(id);
    }

    function showPart(index) {
        if (slideOf(primary)?.parts?.length)
            part = index;
    }

    // The preview follows the caret among the parts of the slide shown.
    function caretAt(line) {
        const node = primary === "title" || selection.length > 1 ? null : slideOf(primary);
        const index = node?.parts ? Logic.partAt(node, line) : -1;
        if (index >= 0)
            part = index;
    }

    // ↑ and ↓ from Slide, as in the structure.
    function walk(step, extend) {
        tree.moveCursor(step, extend);
    }

    function documentLabel(path) {
        return backend.documents.find(item => item.path === path)?.label ?? "";
    }

    function documentFolder() {
        return doc ? doc.slice(0, doc.lastIndexOf("/")) : Quickshell.env("HOME");
    }

    function notify(message, failed) {
        statusNotice = message;
        statusFailed = !!failed;
        noticeTimer.restart();
    }
    Timer {
        id: noticeTimer
        interval: 8000
        onTriggered: window.statusNotice = ""
    }

    // --- Selection ------------------------------------------------------------------------------

    function setSelection(path, ids, main, showSource, shownPart) {
        const changedDocument = path !== doc;
        part = shownPart ?? -1;
        doc = path;
        selection = ids;
        primary = main;
        followed = slideOf(main)?.hash ?? "";
        tree.rebuild();
        if (showSource !== false)
            // The caret goes to the part asked for, after the line that opens it.
            showSelection(currentPart < 0 ? undefined
                : slideOf(main).parts[currentPart].start + (currentPart ? 1 : 0));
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

    function select(row, mode) {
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
            const from = tree.rows.findIndex(item => item.doc === doc && item.id === primary);
            const to = tree.rows.findIndex(item => item.doc === doc && item.id === row.id);
            if (from >= 0 && to >= 0) {
                const ids = tree.rows.slice(Math.min(from, to), Math.max(from, to) + 1)
                    .filter(item => item.doc === doc && !["document", "cover", "part"].includes(item.kind))
                    .map(item => item.id);
                part = -1;
                selection = ids;
                showSelection();
            }
        } else {
            setSelection(row.doc, [row.id], row.id);
        }
    }

    function toggle(row) {
        expanded = Object.assign({}, expanded, {[row.key]: !row.open});
        tree.rebuild();
        prioritize();
    }

    function foldAll(keys, fold) {
        const changed = Object.assign({}, expanded);
        for (const key of keys)
            changed[key] = !fold;
        expanded = changed;
        tree.rebuild();
        prioritize();
    }

    function treeChanged(path) {
        tree.rebuild();
        const data = backend.trees[path];
        if (pendingSelect && pendingSelect.doc === path) {
            const wanted = pendingSelect;
            pendingSelect = null;
            const byHash = wanted.hash
                ? Logic.slidesOf(data.tree).find(node => node.hash === wanted.hash) : null;
            const node = byHash ?? Logic.find(data.tree, wanted.id) ?? Logic.slidesOf(data.tree)[0];
            setSelection(path, [node?.id ?? "doc"], node?.id ?? "doc");
            tree.reveal();
            // Nothing is written before the previous session has been taken up again.
            restored = true;
        } else if (path === doc && primary !== "doc" && primary !== "title" && editor.doc === path) {
            // Node ids are positions. While typing, follow the edited lines; after a change made
            // elsewhere, follow the slide itself.
            const same = !editor.inFlight && followed
                ? Logic.slidesOf(data.tree).find(item => item.hash === followed) : null;
            const current = Logic.find(data.tree, primary);
            const moved = same && !(current && (current.hash === followed || current.kind !== "slide"));
            const node = moved ? same : Logic.atLine(data.tree, editor.startLine);
            if (node && selection.length < 2) {
                selection = [node.id];
                primary = node.id;
                followed = slideOf(node.id)?.hash ?? "";
                tree.rebuild();
            }
        }
    }

    function focusEditor() {
        overview = false;
        dockMaximized = false;
        editor.focusEditor();
    }

    // --- Dock -----------------------------------------------------------------------------------

    function toggleDock() {
        const hidden = overview;
        overview = false;
        dockOpen = hidden || !dockOpen;
        if (!dockOpen)
            dockMaximized = false;
        else
            Qt.callLater(dock.focusActive);
    }

    function maximizeDock(maximized) {
        dockMaximized = maximized;
        if (maximized)
            dockOpen = true;
    }

    // Brings the log forward; the sessions of the other tabs go on.
    function showRenderLog() {
        overview = false;
        dockOpen = true;
        dockKind = "log";
    }

    function focusTree() {
        tree.focusTree();
    }

    function prioritize() {
        backend.send("priority", {ids: (slideOf(primary) ? [slideOf(primary).id] : []).concat(tree.visibleSlides())});
    }

    function render() {
        if (doc)
            backend.send("render", {doc, execute: executeCode,
                priority: (slideOf(primary) ? [slideOf(primary).id] : []).concat(tree.visibleSlides())});
    }

    // --- Operations -----------------------------------------------------------------------------

    function operate(op, args) {
        // Fixed now: the selection may move on before the file is written.
        const source = args.doc || doc;
        const ids = (args.ids || selection).filter(id => id !== "doc" && id !== "title");
        // Unsaved typing goes first: structural edits work on the file.
        editor.whenSaved(() => {
            const data = backend.trees[source];
            if (!data || (!ids.length && !["new", "ungroup", "rename"].includes(op)))
                return;
            const other = args.dstDoc ? backend.trees[args.dstDoc] : null;
            backend.send("op", Object.assign({op, doc: source, ids, rev: data.rev,
                dstRev: other ? other.rev : ""}, args, {ids}));
        });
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
        if (found?.neighbour)
            operate("move", {target: found.neighbour.id, where: direction < 0 ? "before" : "after"});
        else if (found && found.parent.kind !== "document")
            operate("move", {target: found.parent.id, where: direction < 0 ? "before" : "after"});
    }

    function newSlide() {
        if (!doc)
            return;
        operate("new", {target: primary, value: /\/en\//.test(doc) ? "New slide" : "Nouvelle slide"});
    }

    function group() {
        prompt.ask("Name of the block", "", name => operate("group", {value: name}));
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
        return {doc: path, id, editable: true, value: block ? node.title : node.name || node.title,
            text: Logic.label(node), untitled: !node.title && !node.name};
    }

    readonly property var selectedName: selection.length === 1 ? nameSubject(doc, primary) : null

    // A slide keeps its heading: its name is a comment of the source, removed when emptied.
    function renameNode(subject, value) {
        const now = nameSubject(subject.doc, subject.id);
        // Ids are positions: the node may no longer be the one that was being named.
        if (!now.editable || now.value !== subject.value) {
            notify("Not renamed: the document changed meanwhile.", true);
            return;
        }
        operate("rename", {doc: subject.doc, ids: [subject.id], target: subject.id, value});
    }

    function rename() {
        tree.editName();
    }

    function undo(redo) {
        editor.whenSaved(() => backend.send("undo", {redo: !!redo}));
    }

    // From the first slide, in full screen; the layout and the selection stay as they are.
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
        if (currentSlide)
            backend.send("live", {doc, hash: currentSlide.hash, step: preview.step});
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
        // A hidden editor keeps its geometry, now under another column.
        if (editor.visible)
            editor.dropResourceAt(item, x, y, path);
    }

    function insertResource(path) {
        focusEditor();
        editor.insertResource(path);
    }

    function assistantContext(scope, reply) {
        editor.whenSaved(() => {
            const data = backend.trees[doc];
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
                reply(Object.assign(part, {doc, title: "Selected text", label: documentLabel(doc),
                    folder: documentFolder(), editable: true,
                    resources: resources.selected.map(path => path.slice(documentFolder().length + 1))}));
                return;
            }
            if (scope === "document") {
                range = {start: 0, end: data.lineCount};
                title = "Whole lecture";
            } else if (scope === "slide" || scope === "block") {
                let node = Logic.find(data.tree, primary);
                if (scope === "slide" && node && node.kind !== "slide")
                    node = Logic.slidesOf(node)[0];
                if (scope === "block") {
                    const line = node?.start ?? -1;
                    Logic.walk(data.tree, item => {
                        if (item.kind === "block" && item.start <= line && line < item.end)
                            node = item;
                    });
                }
                range = node ? {start: node.start, end: node.textEnd} : null;
                title = node ? Logic.label(node) : "";
            }
            if (!range) {
                reply(null);
                return;
            }
            pendingSource = {token: -2, done: event => reply({doc, start: event.start, text: event.text,
                title, label: documentLabel(doc), folder: documentFolder(), resources: resources.selected.map(path => path.slice(documentFolder().length + 1)),
                editable: scope !== "selection" || contiguous})};
            backend.send("source", {doc, start: range.start, end: range.end, token: -2});
        });
    }

    // The assistant of the dock, asked about the text selected in the editor.
    function askAssistant() {
        dockMaximized = false;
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
        if (event.type === "source" && pendingSource?.token === event.token) {
            const request = pendingSource;
            pendingSource = null;
            request.done(event);
        } else if (event.type === "saved" && event.token === -3) {
            notify("Changes applied.");
            showSelection();
        } else if (event.type === "unsaved" && event.token === -3) {
            notify("Not applied: " + event.message, true);
        } else if (event.type === "conflict" && event.token === -3) {
            notify("Not applied: these lines changed since the question was asked.", true);
        } else if (event.type === "selected" && event.op === "rename") {
            // Renaming may end by selecting something else: only the lines shown are read again.
            if (event.doc === doc)
                setSelection(doc, selection, primary);
        } else if (event.type === "selected") {
            if (event.doc !== doc) {
                expanded = Object.assign({}, expanded, {[event.doc]: true});
            }
            const ids = event.ids.length ? event.ids : [];
            const data = backend.trees[event.doc];
            if (ids.length) {
                setSelection(event.doc, ids, ids[0]);
                tree.reveal();
            } else if (data) {
                const node = Logic.atLine(data.tree, editor.startLine) ?? Logic.slidesOf(data.tree).pop();
                setSelection(event.doc, [node?.id ?? "doc"], node?.id ?? "doc");
            }
        } else if (event.type === "undone") {
            const data = backend.trees[doc];
            if (data) {
                const node = primary === "doc" ? null : Logic.atLine(data.tree, editor.startLine);
                setSelection(doc, [node?.id ?? "doc"], node?.id ?? "doc", false);
                showSelection();
            }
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
        } else if (event.type === "removed") {
            notify("A document was removed: " + documentLabel(event.doc), true);
        } else if (event.type === "render") {
            if (event.state === "error") {
                // Present leaves the layout alone: its own message says what happened.
                if (!presenting)
                    showRenderLog();
                notify("Render failed: the last valid thumbnails are kept.", true);
            } else if (event.state === "ok" && !event.exact) {
                notify("Some rendered slides could not be matched to the source.", true);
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
        onActivated: window.render()
    }

    // --- Interface ------------------------------------------------------------------------------

    Rectangle {
        id: content
        objectName: "surface"
        anchors.fill: parent
        color: Shared.Config.surface
        focus: true
        // Undo and redo from any pane. A text field or a terminal keeps these keys for itself.
        Keys.onPressed: event => {
            // Qt leaves Ctrl+Y to whoever wants it, text fields included: theirs is not the deck's.
            const typing = content.Window.activeFocusItem?.cursorPosition !== undefined;
            event.accepted = (event.modifiers & Qt.ControlModifier)
                && (event.key === Qt.Key_Z || event.key === Qt.Key_Y && !typing)
                && !folderPicker.active && !reviewer.visible && !prompt.visible;
            if (event.accepted)
                window.undo(event.key === Qt.Key_Y || event.modifiers & Qt.ShiftModifier);
        }

        // The toolbar is the header of the window.
        Rectangle {
            width: parent.width
            height: columns.y - Shared.Config.borderWidth
            color: Shared.Config.surfaceHeader
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            RowLayout {
                Layout.fillWidth: true
                Layout.margins: 6
                spacing: Shared.Config.compactSpacing

                // The working folder, by its parent and itself: many are named alike.
                Shared.PopupActionButton {
                    id: courseButton
                    objectName: "folderButton"
                    compact: true
                    implicitWidth: folder.implicitWidth + 2 * Shared.Config.controlSpacing
                    tooltip: backend.course ? backend.course.path + "\nCtrl+O" : "Choose the working folder (Ctrl+O)"
                    onClicked: window.pickFolder()
                    contentItem: RowLayout {
                        id: folder
                        spacing: Shared.Config.compactSpacing
                        Caption {
                            text: "\ueaf7"
                            font.pixelSize: Shared.Config.iconSize
                        }
                        Caption {
                            objectName: "folderLabel"
                            Layout.fillWidth: true
                            Layout.maximumWidth: 360
                            text: backend.course?.path.split("/").filter(Boolean).slice(-2).join(" / ")
                                ?? "Open folder"
                            // The folder itself stays readable.
                            elide: Text.ElideLeft
                        }
                        Caption {
                            text: "\ueab4"
                            color: Shared.Config.textSecondary
                        }
                    }
                }
                // The document, or for a few seconds what the application has to say.
                Caption {
                    objectName: "notice"
                    Layout.fillWidth: true
                    Layout.leftMargin: Shared.Config.compactSpacing
                    text: window.statusNotice || (window.doc ? window.documentLabel(window.doc) : "")
                    color: window.statusNotice && window.statusFailed ? Shared.Config.danger
                        : Shared.Config.textSecondary
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    text: window.executeCode ? "Code: run" : "Code: skip"
                    tooltip: "Whether rendering executes the code cells of the document"
                    onClicked: {
                        window.executeCode = !window.executeCode;
                        window.render();
                    }
                }
                Shared.Separator {
                    implicitWidth: Shared.Config.borderWidth
                    implicitHeight: Shared.Config.controlHeight - 8
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "\uebf3"
                    // Overview is the structure alone: there is nothing to hide there.
                    enabled: !window.overview
                    tooltip: "Structure"
                    onClicked: window.structureOpen = !window.structureOpen
                }
                Shared.Separator {
                    implicitWidth: Shared.Config.borderWidth
                    implicitHeight: Shared.Config.controlHeight - 8
                }
                // The two layouts, the active one marked, then the presentation itself.
                Shared.PopupActionButton {
                    compact: true
                    quiet: !window.overview
                    glyph: "\ueb86"
                    tooltip: "Overview (Ctrl+Shift+O)"
                    onClicked: window.overview = true
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: window.overview
                    glyph: "\uebf7"
                    tooltip: "Edit"
                    onClicked: window.overview = false
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "\udb81\udc0d"
                    enabled: window.doc !== ""
                    tooltip: "Present"
                    onClicked: window.present()
                }
            }

            Shared.Separator { Layout.fillWidth: true }

            RowLayout {
                id: columns
                Layout.fillWidth: true
                Layout.fillHeight: true
                // The panes size themselves from this row: its own size must not depend on them.
                Layout.preferredWidth: 100
                Layout.preferredHeight: 100
                spacing: 0

                readonly property bool showTree: window.structureOpen || window.overview
                readonly property bool showSide: !window.overview
                readonly property bool showEditor: !window.overview

                // Widths kept from a larger window must leave the other columns usable.
                function structureFit(wanted) {
                    return Math.max(220, Math.min(wanted, width - (showSide ? 260 : 0) - (showEditor ? 300 : 0)));
                }
                function editorFit(wanted) {
                    return Math.max(300, Math.min(wanted, width - (showTree ? structureColumn : 0)
                        - (showSide ? 260 : 0)));
                }
                readonly property real structureColumn: structureFit(width * window.structureShare)

                StructurePane {
                    id: tree
                    visible: columns.showTree
                    Layout.fillHeight: true
                    Layout.fillWidth: !columns.showSide && !columns.showEditor
                    Layout.preferredWidth: columns.structureColumn
                    backend: backend
                    app: window
                    thumbWidth: window.overview ? 240 : Math.max(96, Math.min(176, width * 0.3))
                }

                Splitter {
                    visible: columns.showTree && (columns.showSide || columns.showEditor)
                    Layout.fillHeight: true
                    onMoved: delta => window.structureShare
                        = columns.structureFit(tree.width + delta) / columns.width
                }

                // The presentation: the current slide and, under it, the resources it can use. Placed by
                // hand: the slide's height follows the column's width, which a layout cannot settle.
                Item {
                    id: side
                    visible: columns.showSide
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 200
                    Layout.preferredWidth: 100
                    Layout.margins: 4

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: -Shared.Config.compactSpacing
                        color: Shared.Config.surfacePanel
                    }

                    readonly property bool split: window.previewOpen && window.resourcesOpen
                    readonly property real gap: split ? slideDivider.implicitHeight : rule.implicitHeight
                    readonly property real resourcesHeight: !window.resourcesOpen ? resources.implicitHeight
                        : !window.previewOpen ? height - gap - preview.implicitHeight
                        : window.resourceShare > 0 ? height * window.resourceShare
                        : Math.max(height * 0.3, height - gap - preview.heightFor(width))

                    PreviewPane {
                        id: preview
                        width: side.width
                        height: open ? Math.max(0, side.height - side.gap - side.resourcesHeight) : implicitHeight
                        open: window.previewOpen
                        onToggled: window.previewOpen = !window.previewOpen
                        backend: backend
                        app: window
                        slide: window.currentSlide
                        part: window.currentPart
                    }
                    Splitter {
                        id: slideDivider
                        visible: side.split
                        horizontal: true
                        y: preview.height
                        width: side.width
                        height: implicitHeight
                        onMoved: delta => window.resourceShare = Math.max(0.1, Math.min(0.75,
                            (resources.height - delta) / side.height))
                    }
                    Shared.Separator {
                        id: rule
                        visible: !side.split
                        y: preview.height
                        width: side.width
                    }
                    ResourcePane {
                        id: resources
                        y: preview.height + side.gap
                        width: side.width
                        height: side.resourcesHeight
                        open: window.resourcesOpen
                        onToggled: window.resourcesOpen = !window.resourcesOpen
                        split: window.resourceSplit
                        onSplitMoved: share => window.resourceSplit = share
                        backend: backend
                        app: window
                    }
                }

                Splitter {
                    visible: columns.showSide && columns.showEditor
                    Layout.fillHeight: true
                    onMoved: delta => window.implementationShare
                        = columns.editorFit(centre.width - delta) / columns.width
                }

                // The editor and, under it, the dock of assistants, terminals and render log.
                ColumnLayout {
                    id: centre
                    visible: columns.showEditor
                    Layout.fillWidth: !columns.showSide
                    Layout.fillHeight: true
                    Layout.preferredWidth: columns.editorFit(columns.width * window.implementationShare)
                    spacing: 0

                    EditorPane {
                        id: editor
                        visible: !window.dockMaximized
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.preferredHeight: 100
                        Layout.margins: 4
                        backend: backend
                        app: window
                    }
                    Splitter {
                        visible: window.dockOpen && !window.dockMaximized
                        horizontal: true
                        Layout.fillWidth: true
                        onMoved: delta => window.dockHeight = Math.max(240, Math.min(columns.height - 160,
                            dock.height - delta))
                    }
                    Shared.Separator {
                        visible: !window.dockOpen
                        Layout.fillWidth: true
                    }
                    Dock {
                        id: dock
                        Layout.fillWidth: true
                        Layout.fillHeight: window.dockMaximized
                        Layout.preferredHeight: !window.dockOpen ? headerHeight
                            : Math.max(headerHeight, Math.min(window.dockHeight, columns.height - 160))
                        Layout.margins: 4
                        app: window
                        backend: backend
                        service: assistantService
                        overlay: content
                        foldedHeight: window.dockHeight
                    }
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
            Caption {
                id: ghostText
                anchors.centerIn: parent
            }
        }

        Column {
            visible: !backend.course
            anchors.centerIn: parent
            spacing: 12

            Caption {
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

        ColorDialog {
            id: colorDialog
            objectName: "colorDialog"
            anchors.fill: parent
        }

        PromptDialog {
            id: prompt
            anchors.fill: parent
        }

        ReviewDialog {
            id: reviewer
            anchors.fill: parent
            onApplied: proposal => editor.whenSaved(() => backend.send("edit", {doc: proposal.doc,
                start: proposal.start, base: proposal.base, text: proposal.text, token: -3, whole: true}))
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
                color: "#a0000000"
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.AllButtons
                    hoverEnabled: true
                    onWheel: wheel => wheel.accepted = true
                }
                Rectangle {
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
