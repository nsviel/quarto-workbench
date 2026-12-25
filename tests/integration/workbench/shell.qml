//@ pragma Env QS_NO_RELOAD_POPUP=1
pragma ComponentBehavior: Bound

// Test shell copied by run.py next to a copy of the configuration: the real window, driven over IPC.
import "./src/ui/controls/ColorNotation.js" as Notation
import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "./src/workbench"

ShellRoot {
    id: shell
    WorkbenchWindow { id: window }
    // Real pointer events, delivered to the window as the compositor would.
    TestCase {
        id: mouse
        parent: window.contentItem
        name: "pointer"
        when: false
    }
    property string reply: ""
    property point held: Qt.point(0, 0)
    property int textReports: 0
    Connections {
        id: watched
        target: null
        function onTextChanged() { shell.textReports++; }
    }

    function find(item, type) {
        if (item.toString().startsWith(type))
            return item;
        for (const child of item.children) {
            const found = find(child, type);
            if (found)
                return found;
        }
        return null;
    }

    function descendant(item, property) {
        for (const child of item.children) {
            if (child.hasOwnProperty(property))
                return child;
            const found = descendant(child, property);
            if (found)
                return found;
        }
        return null;
    }

    function named(item, name) {
        if (item.objectName === name)
            return item;
        for (const child of item.children) {
            const found = named(child, name);
            if (found)
                return found;
        }
        return null;
    }

    // The visible item showing this text, tooltip or accessible name.
    function control(item, label, textOnly) {
        if (!item.visible)
            return null;
        for (const child of item.children) {
            const found = control(child, label, textOnly);
            if (found)
                return found;
        }
        return (textOnly ? [item.text] : [item.text, item.tooltip, item.title, item.objectName, item.Accessible?.name])
            .includes(label)
            ? item : null;
    }

    property var marked: []

    // The longest the interface thread went without running, while being watched.
    property real beatAt: 0
    property real beatGap: 0
    Timer {
        id: beat
        interval: 4
        repeat: true
        onTriggered: {
            const now = Date.now();
            shell.beatGap = Math.max(shell.beatGap, now - shell.beatAt);
            shell.beatAt = now;
        }
    }

    // The tests' channel: one connection, one request a line, answered in order. A `qs ipc` process
    // for each call cost more than most calls; the functions are those of the handler below.
    SocketServer {
        active: true
        path: Quickshell.env("QWB_TEST_SOCKET") ?? ""
        handler: Socket {
            id: client
            parser: SplitParser {
                onRead: line => {
                    client.write(shell.serve(line) + "\n");
                    client.flush();
                }
            }
        }
    }
    function serve(line: string): string {
        try {
            const [name, values] = JSON.parse(line);
            const result = api[name](...values) ?? null;
            // Answered once what the call changed is laid out: a menu opens before its entries have
            // their place, and a click sent meanwhile is lost. Not once the window is closed: waiting
            // there would let the application leave before it has answered.
            const shown = mouse.Window.window;
            if (shown?.visible && mouse.isPolishScheduled(shown))
                mouse.waitForPolish(shown);
            return JSON.stringify({result});
        } catch (error) {
            return JSON.stringify({error: `${error}\n${error.stack}`});
        }
    }

    IpcHandler {
        id: api
        target: "test"

        function watchGaps(): void {
            shell.beatAt = Date.now();
            shell.beatGap = 0;
            beat.start();
        }
        function longestGap(): real {
            beat.stop();
            return shell.beatGap;
        }

        function mode(name: string): void { window.setMode(name); }
        // How long the interface was held by a change of mode, the rows rebuilt and laid out.
        function timedMode(name: string): real {
            const start = Date.now();
            window.setMode(name);
            const board = named(window.contentItem, "overview");
            for (const view of board.views())
                view.view.forceLayout();
            return Date.now() - start;
        }
        // What each presentation shows in Overview, in any mode.
        function overviewRows(): string {
            const board = named(window.contentItem, "overview");
            return JSON.stringify({mode: window.overviewMode, primary: window.primary, selection: window.selection,
                doc: window.doc,
                views: board.columns.map(column => ({title: board.rows[column.head].heading ?? "",
                    headSelected: board.isSelected(board.rows[column.head]),
                    rows: board.rows.slice(column.head + 1, column.head + 1 + column.count).map(row => ({kind: row.kind,
                        title: row.title, count: row.count ?? null, open: row.open, tint: row.tint ?? null,
                        description: row.node?.description ?? "", selected: board.isSelected(row)}))}))});
        }
        // The contact sheets as laid out: the cells to a line, and what is on screen.
        function sheetLayout(): string {
            const board = named(window.contentItem, "overview");
            const sheets = board.views().filter(view => view.objectName === "sheet");
            const cells = [], groups = [];
            for (const sheet of sheets) {
                const visit = item => {
                    if (item.objectName === "sheetCell" && item.row) {
                        const at = item.mapToItem(board, 0, 0);
                        cells.push({title: item.row.title, doc: item.row.doc.split("/").slice(-2)[0],
                            banded: named(item.parent, "sheetBand").visible, column: sheets.indexOf(sheet),
                            x: Math.round(at.x), y: Math.round(at.y), width: item.width, height: item.height,
                            inside: item.mapToItem(sheet, item.width, 0).x <= sheet.width});
                    } else if (item.objectName === "sheetGroup" && item.visible) {
                        groups.push({title: item.title, count: item.count, open: item.row.open,
                            column: sheets.indexOf(sheet), y: Math.round(item.mapToItem(board, 0, 0).y)});
                    }
                    item.children.forEach(visit);
                };
                visit(sheet);
            }
            return JSON.stringify({visible: sheets.length > 0, width: board.width, sheets: sheets.length,
                columns: sheets[0]?.columns ?? 0,
                cells: cells.sort((a, b) => a.column - b.column || a.y - b.y || a.x - b.x),
                groups: groups.sort((a, b) => a.column - b.column || a.y - b.y)});
        }
        // The triangle of a block of a contact sheet.
        function foldGroup(document: string, title: string): void {
            const at = rowPoint(document, title, 0.5);
            const board = named(window.contentItem, "overview");
            const head = board.rows.findIndex(row => row.column
                && [row.title, row.detail, window.documentPath(row.doc)].includes(document));
            const sheet = board.views().find(view => view.head === head);
            mouse.mouseClick(window.contentItem, sheet.mapToItem(window.contentItem, sheet.margin + 14, 0).x, at.y);
        }
        // What Overview draws, delegate by delegate, to compare a mode with itself.
        function modeLayout(): string {
            const board = named(window.contentItem, "overview");
            const drawn = [];
            for (const view of board.views()) {
                for (let i = view.first; i < view.first + view.count; ++i) {
                    const row = board.rows[i];
                    const item = view.itemAt(i);
                    if (!item)
                        continue;
                    const at = item.mapToItem(board, 0, 0);
                    const image = named(item, "thumbnail");
                    const pictured = !!image && image.parent.visible;
                    // How far the middle of the title is from that of the picture beside it.
                    const label = pictured ? named(item, "rowLabel") : null;
                    const offset = label ? Math.abs(label.y + label.height / 2
                        - image.parent.y - image.parent.height / 2) : 0;
                    drawn.push([row.kind, row.title, Math.round(at.x), Math.round(at.y), Math.round(item.width),
                        Math.round(item.height), pictured, Math.round(offset)]);
                }
            }
            return JSON.stringify(drawn);
        }
        // The cards of the Blocks mode on screen.
        function blockCards(): string {
            const board = named(window.contentItem, "overview");
            const cards = [];
            for (const view of board.views()) {
                for (let i = view.first; i < view.first + view.count; ++i) {
                    const item = view.view.itemAtIndex(i - view.first);
                    if (!item?.card)
                        continue;
                    const about = named(item, "blockDescription");
                    cards.push({title: board.rows[i].title, text: about.text, height: item.height,
                        area: named(item, "blockArea").visible, tint: item.tint.toString(),
                        fits: about.y + about.height <= item.height});
                }
            }
            return JSON.stringify(cards);
        }
        // A double click on the description of a block, then what the dialog holds.
        function describe(document: string, title: string): void {
            const board = named(window.contentItem, "overview");
            const at = rowPoint(document, title, 0.5);
            const head = board.rows.findIndex(row => row.column
                && [row.title, row.detail, window.documentPath(row.doc)].includes(document));
            const index = board.rows.findIndex((row, i) => i > head && row.title === title);
            const item = board.viewOf(index).itemAt(index);
            const low = item.mapToItem(window.contentItem, 120, item.height - 10);
            mouse.mouseDoubleClickSequence(window.contentItem, low.x, low.y);
        }
        function writeDescription(text: string): bool {
            const area = named(window.contentItem, "promptArea");
            if (!area.visible)
                return false;
            area.text = text;
            named(window.contentItem, "promptArea").forceActiveFocus();
            mouse.keyClick(Qt.Key_Return, Qt.ControlModifier);
            return true;
        }
        function toggleDisplayed(document: string): void {
            const item = projectItems().find(entry => entry.entry.name === document);
            mouse.mouseClick(named(item, "displayToggle"));
        }
        function shownState(): string {
            const project = named(window.contentItem, "projectPane");
            return JSON.stringify({entries: projectItems().map(item => [item.entry.name, item.entry.shown, item.current]),
                text: named(project, "projectShown").text,
                nothing: named(named(window.contentItem, "overview"), "nothingShown").visible});
        }
        function topBar(): string {
            const x = name => named(window.contentItem, name).mapToItem(window.contentItem, 0, 0).x;
            return JSON.stringify({project: named(window.contentItem, "folderLabel").text,
                presentation: named(window.contentItem, "presentationName").text,
                order: [x("folderButton"), x("presentationButton")],
                fills: ["folderButton", "presentationButton"].map(name =>
                    named(window.contentItem, name).background.color.a),
                modes: [x("editorMode"), x("overviewMode")]});
        }
        // The header of Overview, its modes then its title, and what that of the resources is about.
        function overviewHeader(): string {
            const x = name => Math.round(named(window.contentItem, name).mapToItem(window.contentItem, 0, 0).x);
            return JSON.stringify({segments: ["modeStructure", "modeBlocks", "modeThumbnails"].map(x),
                title: Math.round(named(named(window.contentItem, "overview"), "structureHeader")
                    .mapToItem(window.contentItem, 0, 0).x),
                resources: named(named(window.contentItem, "resourcesHeader"), "headerDetail").text});
        }
        // The refinements of the rows drawn by the Structure view of the mode shown.
        function structureLook(): string {
            const board = named(window.contentItem, window.overview ? "overview" : "tree");
            const views = window.overview ? board.views() : [board];
            const found = [];
            for (const view of views) {
                for (let i = view.first; i < view.first + view.count; ++i) {
                    const item = view.view.itemAtIndex(i - view.first);
                    if (!item)
                        continue;
                    const number = named(item, "rowNumber"), label = named(item, "rowLabel");
                    const highlight = named(item, "rowHighlight"), area = named(item, "groupArea");
                    found.push({title: item.row.title, kind: item.row.kind, height: item.height,
                        label: label.text,
                        number: number.visible ? number.text : "",
                        beside: number.visible && item.height < 40 && number.x >= label.x + label.width,
                        below: !number.visible || item.height < 40 || number.y >= label.y + (label.height + label.contentHeight) / 2 - 1
                            && number.y + number.height <= item.height,
                        area: area ? [area.topLeftRadius, area.bottomLeftRadius] : null,
                        joined: named(item, "rowJoin").visible,
                        grounds: [String(named(board, "structureGround")?.color
                            ?? named(board.pane, "structureGround").color), area ? String(area.color) : ""],
                        radius: highlight.radius, inset: highlight.x > 0 && highlight.width < item.width,
                        bold: label.font.bold});
                }
            }
            return JSON.stringify(found);
        }
        // The indicators as they are written: the project, each column header and each row.
        function indicators(): string {
            const board = named(window.contentItem, "overview");
            const project = find(window.contentItem, "ProjectPane");
            const bars = {};
            const collect = item => {
                if (item.objectName === "volumeBar" && item.parent.visible)
                    bars[item.parent.entry.relative] = Math.round(100 * item.fraction);
                item.children.forEach(collect);
            };
            collect(project);
            const hidden = named(project, "projectHidden");
            const total = named(project, "projectTotal");
            return JSON.stringify({project: total.text,
                truncated: total.truncated || hidden.truncated
                    || board.views().some(view => named(view, "columnCount").truncated
                        || named(view, "columnCount").x < 0),
                // The counts kept on the trees they were read from, not yet asked for again.
                kept: Object.keys(project.backend.trees).filter(path => project.backend.trees[path].stats)
                    .map(path => path.split("/").slice(-2)[0]).sort(),
                hidden: hidden.visible ? hidden.text : "", bars,
                columns: board.views().map(view => {
                    const rows = [], overlaps = [];
                    for (let i = view.first; i < view.first + view.count; ++i) {
                        const item = view.view.itemAtIndex(i - view.first);
                        if (!item)
                            continue;
                        const total = named(item, "rowCount"), label = named(item, "rowLabel");
                        if (!total.visible)
                            continue;
                        rows.push([board.rows[i].title, total.text]);
                        if (label.x + label.width > total.x)
                            overlaps.push(board.rows[i].title);
                    }
                    return {head: named(view, "columnCount").text, summary: board.rows[view.head]?.summary ?? "",
                        rows, overlaps};
                })});
        }
        // The pictures of the rows on screen: how many there should be, and how many are shown.
        function pictures(): string {
            const board = named(window.contentItem, "overview");
            const result = {rows: 0, ready: 0, sources: []};
            for (const view of board.views()) {
                const range = view.onScreen ? view.visibleRange() : null;
                for (let i = range?.first ?? 0; range && i <= range.last; ++i) {
                    const item = board.rows[i]?.slide ? view.itemAt(i) : null;
                    const image = item ? named(item, "thumbnail") : null;
                    if (!image || !image.parent.visible)
                        continue;
                    result.rows++;
                    if (image.status !== Image.Ready)
                        result.missing = (result.missing ?? []).concat([board.rows[i].title]);
                    if (image.status === Image.Ready) {
                        result.ready++;
                        result.sources.push(board.rows[i].title + "=" + image.source.toString().split("/").pop());
                    }
                }
            }
            return JSON.stringify(result);
        }
        function focusOverview(): void { named(window.contentItem, "overview").focusTree(); }
        function openAll(open: bool): void { window.openAll(open); }
        function scrollBoard(column: int, fraction: real): void {
            const views = named(window.contentItem, "overview").views();
            const view = views[Math.min(column, views.length - 1)];
            view.restore(fraction * view.view.contentHeight);
        }

        function click(label: string): bool {
            const item = control(window.contentItem, label) ?? control(mouse.Window.window?.contentItem ?? window.contentItem, label);
            if (!item)
                return false;
            mouse.mouseClick(item, Math.min(12, item.width / 2), item.height / 2);
            return true;
        }

        // Key events do not reach an offscreen window: the focused field is filled and accepted.
        function accept_field(text: string): bool {
            mouse.Window.window.requestActivate();
            mouse.wait(100);
            const field = mouse.Window.window.activeFocusItem;
            if (!field?.accepted)
                return false;
            field.text = text;
            field.accepted();
            return true;
        }

        // A menu entry is told by its text: a button elsewhere may have the same tooltip.
        function pick(menuEntry: string): bool {
            const item = control(mouse.Window.window.contentItem, menuEntry, true);
            if (item)
                mouse.mouseClick(item);
            return !!item;
        }

        function dragSplitter(name: string, dx: real, dy: real): void {
            const splitter = named(window.contentItem, name);
            const x = splitter.width / 2, y = splitter.height / 2;
            const at = splitter.mapToItem(window.contentItem, x, y);
            mouse.mousePress(window.contentItem, at.x, at.y);
            for (let step = 1; step <= 5; ++step)
                mouse.mouseMove(window.contentItem, at.x + dx * step / 5, at.y + dy * step / 5);
            mouse.mouseRelease(window.contentItem, at.x + dx, at.y + dy);
        }

        function resources(): string {
            const pane_ = pane("ResourcePane");
            const viewer = named(pane_, "resourceViewer");
            return JSON.stringify({current: pane_.current, selected: pane_.selected, details: viewer.details,
                shown: viewer.shown, textual: viewer.textual, width: viewer.width, height: viewer.height,
                tree: named(pane_, "resourceTree").width, split: window.resourceSplit});
        }
        // A wheel notch over the tree and over the text shown, then where each of them is.
        function resourceWheel(name: string): real {
            const found = named(pane("ResourcePane"), name);
            const view = name === "resourceTree" ? found : named(found, "viewerText");
            mouse.mouseWheel(found, found.width / 2, found.height / 2, 0, -240);
            mouse.wait(50);
            return view.contentY - view.originY;
        }
        // What a drop from another application does over a row: offscreen there is no such drag.
        function resourceDrop(row: string, file: string): string {
            const pane_ = pane("ResourcePane");
            const tree = named(pane_, "resourceTree");
            const index = pane_.rows.findIndex(item => item.name === row);
            tree.positionViewAtIndex(index, ListView.Contain);      // the wheel may have left it
            const at = tree.mapToItem(tree.parent, 8, 22 * index + 11 - tree.contentY + tree.originY);
            const folder = pane_.folderAt(at.x, at.y);
            pane_.take(["file://" + encodeURI(file)], folder);
            return folder;
        }
        function resourceKey(key: int): void { pane("ResourcePane").handleKey(key); }
        function rightClick(label: string): bool {
            const item = control(window.contentItem, label);
            if (item)
                mouse.mouseClick(item, 4, item.height / 2, Qt.RightButton);
            return !!item;
        }
        // From the viewer or a name of the tree onto the text of the editor.
        function dragToEditor(label: string): void {
            const source = label ? control(window.contentItem, label) : named(window.contentItem, "resourceViewer");
            const from = source.mapToItem(window.contentItem, 6, source.height / 2);
            const editor = pane("EditorPane");
            const to = editor.mapToItem(window.contentItem, editor.width / 2, editor.height / 2);
            mouse.mousePress(window.contentItem, from.x, from.y);
            for (let step = 1; step <= 5; ++step)
                mouse.mouseMove(window.contentItem, from.x + (to.x - from.x) * step / 5,
                    from.y + (to.y - from.y) * step / 5);
            mouse.mouseRelease(window.contentItem, to.x, to.y);
        }

        // Zero for a hidden column: a hidden item keeps its last geometry.
        // The bar under the slide, and the header that carries the messages.
        function status(): string {
            const preview = pane("PreviewPane");
            const bar = named(preview, "slideControls");
            const parts = [...bar.children].filter(item => item.height > 0 && item.width > 0)
                .map(item => [item.x, item.x + item.width]).sort((a, b) => a[0] - b[0]);
            return JSON.stringify({render: preview.renderState, number: named(preview, "slideNumber").text,
                step: preview.step, width: bar.width, parts,
                notice: named(window.contentItem, "notice").text});
        }
        // No quiz filter in the synthetic course: the slide is given several states by hand.
        function fakeStates(count: int): void {
            const preview = pane("PreviewPane");
            const slide = preview.slide;
            const backend = preview.backend;
            const image = backend.thumbs[slide.doc][slide.hash][0];
            backend.patch("thumbs", slide.doc, Object.assign({}, backend.thumbs[slide.doc],
                {[slide.hash]: Array(count).fill(image)}));
        }
        // Left edge and width of the mode switch, and the window width.
        function modeSwitch(): string {
            const item = named(window.contentItem, "modeSwitch");
            return JSON.stringify([item.mapToItem(window.contentItem, 0, 0).x, item.width,
                window.contentItem.width]);
        }
        // Where the items left of the switch end, and where those right of it begin.
        function barSides(): string {
            const item = named(window.contentItem, "modeSwitch");
            const notice = named(window.contentItem, "notice");
            const actions = named(window.contentItem, "windowActions");
            return JSON.stringify([notice.mapToItem(window.contentItem, notice.width, 0).x,
                actions.mapToItem(window.contentItem, 0, 0).x, notice.width]);
        }
        function resize(width: int): void { mouse.Window.window.width = width; }
        function resizeHeight(height: int): void { mouse.Window.window.height = height; }
        function widths(): string {
            const size = name => pane(name).visible ? pane(name).width : 0;
            // The left column: the tree, or the project panel in Overview.
            const project = named(window.contentItem, "projectPane");
            return JSON.stringify({window: window.contentItem.width,
                tree: size("StructurePane") || (project.visible ? project.width : 0),
                work: size("EditorPane"), tools: size("Dock")});
        }

        // The provider sign-in and the terminal tabs it opens.
        function signInState(): string {
            const dock = pane("Dock");
            const login = dock.service.login;
            return JSON.stringify({phase: login.phase, provider: login.provider, successes: login.successes,
                kind: window.dockKind, open: window.dockOpen,
                tabs: dock.terminalSessions.map(session => ({title: session.title, finished: session.finished,
                    code: session.exitCode, selected: dock.terminals.selected === session,
                    focused: session.terminal.activeFocus}))});
        }
        function signInInTerminal(provider: string): void { pane("Dock").service.login.start(provider, true); }

        function pane(name: string): var {
            return find(window.contentItem, name);
        }

        // Everything the layout decides, to tell when it has stopped moving.
        function geometry(): string {
            return widths() + JSON.stringify([layoutState(), dockState(), diagnosticsState()]);
        }
        // What the window will remember.
        function persisted(): string { return JSON.stringify(window.persisted); }
        // What the backend last told of one document, shown or not.
        function renderOf(doc: string): string { return pane("StructurePane").backend.renders[doc]?.state ?? ""; }
        function treeText(doc: string): string { return JSON.stringify(pane("StructurePane").backend.trees[doc] ?? null); }

        function state(): string {
            const editor = pane("EditorPane");
            const backend = pane("StructurePane").backend;
            const data = backend.trees[window.doc];
            return JSON.stringify({
                course: backend.course?.path ?? "", doc: window.doc, primary: window.primary, selection: window.selection,
                editor: editor.current(), startLine: editor.startLine, dirty: editor.dirty,
                inFlight: editor.inFlight, render: backend.renderStatus.state,
                thumbs: Object.keys(backend.thumbs[window.doc] ?? {}).length,
                rows: pane("StructurePane").rows.map(row => [row.kind, row.title, row.id]),
                notice: window.statusNotice, reply: reply, dock: dockState(), layout: layoutState(),
                problems: window.problems.map(item => [item.severity, item.message, item.count]),
                diagnostics: diagnosticsState(),
                tree: data ? data.tree : null
            });
        }

        function presentations(): string {
            const backend = pane("StructurePane").backend;
            const button = named(window.contentItem, "presentationButton");
            return JSON.stringify({shown: button.visible, name: window.documentTitle(window.doc),
                all: window.presentations.map(item => window.documentTitle(item.path)),
                paths: window.presentations.map(item => item.relative),
                path: window.documentPath(window.doc), doc: window.doc,
                log: backend.renderStatus.log, resources: backend.resources.root, classes: backend.completions.classes,
                notice: named(window.contentItem, "notice").text, overview: window.overview,
                columns: named(window.contentItem, "overview").columns.length});
        }
        // The entry of the presentation menu, by its path, short name or title: not a row of the tree
        // bearing the same name. The entries are in the order of the presentations.
        function choosePresentation(label: string): bool {
            const all = window.presentations;
            const index = all.findIndex(item => [item.relative, window.shortNames[item.path],
                window.documentTitle(item.path)].includes(label));
            const titles = all.map(item => window.documentTitle(item.path));
            const entries = [];
            const visit = item => {
                if (item.visible && item.hasOwnProperty("shortcut") && titles.includes(item.text))
                    entries.push(item);
                item.children.forEach(visit);
            };
            visit(mouse.Window.window.contentItem);
            if (index < 0 || entries.length !== all.length)
                return false;
            mouse.mouseClick(entries[index]);
            return true;
        }
        // What the menu of the presentations writes on the right of each entry.
        function presentationHints(): string {
            const titles = window.presentations.map(item => window.documentTitle(item.path));
            const hints = [];
            const visit = item => {
                if (item.visible && item.hasOwnProperty("shortcut") && titles.includes(item.text))
                    hints.push(item.shortcut);
                item.children.forEach(visit);
            };
            visit(mouse.Window.window.contentItem);
            return JSON.stringify(hints);
        }

        // The window closed as by the user: what it remembers is written on the way out.
        function close(): void { window.visible = false; }

        function openFolder(path: string): void {
            window.openFolder(path);
        }

        function picker(): string {
            const host = named(window.contentItem, "folderPicker");
            if (!host.item)
                return "null";
            const browser = descendant(host.item, "navigation");
            const navigation = browser.navigation;
            return JSON.stringify({directory: descendant(host.item, "directory").directory,
                names: navigation.visible.map(entry => entry.name), back: navigation.back,
                filter: navigation.filter, selected: navigation.selectedIds(), hidden: navigation.showHidden,
                favorites: navigation.favorites});
        }
        function pickerDo(action: string, value: string): void {
            const browser = descendant(named(window.contentItem, "folderPicker").item, "navigation");
            if (action === "open")
                browser.open(value);
            else if (action === "filter")
                browser.navigation.filter = value;
            else if (action === "select")
                browser.navigation.select(Number(value), false, false);
            else if (action === "hidden")
                browser.navigation.toggleHidden();
        }
        function pickFolder(): void {
            window.pickFolder();
        }

        function select(title: string, mode: string): void {
            const row = pane("StructurePane").rows.find(row => row.title === title);
            window.select(row, mode || "single");
        }

        function operate(op: string, args: string): void {
            window.operate(op, JSON.parse(args));
        }

        function clickName(field: string): void {
            const item = named(window.contentItem, field);
            mouse.mouseClick(item, Math.min(8, item.width / 2), item.height / 2);
        }

        // The name field: what it shows, where the bar puts it and the line range.
        function nameState(field: string): string {
            const item = named(window.contentItem, field);
            return JSON.stringify({text: item.text, editing: !!item.edited, visible: item.visible,
                height: item.height});
        }

        // Title of the selected row of the structure.
        function rowTitle(): string {
            const tree = pane("StructurePane");
            return tree.rows[tree.indexOfSelection()]?.title ?? "";
        }

        function commented(): bool {
            return window.selectionCommented;
        }

        function shift(direction: int): void {
            window.shift(direction);
        }

        function hover(name: string): void {
            const target = named(window.contentItem, name);
            mouse.mouseMove(target, target.width / 2, target.height / 2);
        }

        function focusTree(): void {
            pane("StructurePane").focusTree();
        }

        // The squares, where their value starts, and the picker.
        function colorState(): string {
            const editor = pane("EditorPane");
            const field = editor.textField;
            const dialog = named(window.contentItem, "colorDialog");
            return JSON.stringify({squares: editor.colorSquares.map(square => {
                    const at = field.positionToRectangle(square.position);
                    return {value: square.value, x: square.x, y: square.y, textX: at.x, textY: at.y};
                }), open: dialog.visible, value: dialog.picker.value, original: dialog.picker.original,
                problem: dialog.picker.problem});
        }
        function clickSquare(value: string): bool {
            const item = named(window.contentItem, "colorSquare:" + value);
            if (item)
                mouse.mouseClick(item, item.width / 2, item.height / 2);
            return !!item;
        }
        // Presses on a control of the picker, at a share of its width and height.
        function pickerPress(name: string, x: real, y: real): void {
            const item = named(named(window.contentItem, "colorDialog"), name);
            mouse.mouseClick(item, x * (item.width - 1), y * item.height);
        }
        function pickerType(text: string): void {
            const field = named(named(window.contentItem, "colorDialog"), "colorValue");
            field.text = text;
            field.textEdited();
        }
        function pipette(program: string, argument: string): bool {
            const picker = named(window.contentItem, "colorDialog").picker;
            picker.pipetteCommand = argument ? [program, argument] : [program];
            return click("Pick a colour on the screen");
        }
        function notate(model: string, r: real, g: real, b: real, a: real): string {
            return Notation.format({r: r, g: g, b: b, a: a}, model);
        }
        function selectRange(from: int, to: int): void {
            pane("EditorPane").textField.select(from, to);
        }

        // Typing and what follows it at once, before the buffer is saved.
        function editThenOperate(text: string, op: string, then: string): void {
            pane("EditorPane").insert(text);
            window.operate(op, {});
            select(then, "single");
        }

        function focusEditor(): void {
            pane("EditorPane").focusEditor();
        }

        function editorState(): string {
            const editor = pane("EditorPane");
            const field = editor.textField;
            return JSON.stringify({text: editor.current().replace(/\n$/, ""), raw: field.text, cursor: field.cursorPosition, start: field.selectionStart,
                end: field.selectionEnd, selected: editor.hasSelection() ? editor.selectedString() : "",
                block: editor.structural, readOnly: field.readOnly, session: editor.snippets.active, loaded: editor.snippets.snippets.length,
                completions: editor.completions.map(item => item.label)});
        }

        function structures(): string {
            const margin = pane("EditorPane").margin;
            return JSON.stringify(margin.boxes.map(box => ({label: box.label, lane: box.lane,
                first: box.first, folded: box.folded, away: box.away, foldable: box.foldable,
                arrowX: margin.guideX(box), headY: box.top + 7 - margin.view.contentY,
                x: margin.lanesX + box.lane * margin.laneWidth + 2,
                y: (box.top + box.bottom) / 2 - margin.view.contentY, top: box.top - margin.view.contentY,
                height: box.bottom - box.top})));
        }

        // What is folded, and what is left in sight.
        function folding(): string {
            const editor = pane("EditorPane");
            return JSON.stringify({available: editor.folding.available,
                folds: editor.folding.folds.map(fold => editor.fileLine(editor.positionOf(fold.at)[0]) + 1),
                chips: editor.folding.chips.map(chip => ({line: chip.line, count: chip.count, y: chip.y,
                    error: chip.error})),
                numbers: editor.visibleLines.map(line => line.number), height: editor.textField.implicitHeight,
                squares: editor.colorSquares.map(square => square.value)});
        }
        function clickFold(line: int): bool {
            const item = named(window.contentItem, "fold:" + line);
            if (item)
                mouse.mouseClick(item, item.width / 2, item.height / 2);
            return !!item;
        }
        function findInSource(text: string): void {
            const editor = pane("EditorPane");
            editor.findText = text;
            editor.findNext(false);
        }

        // The pointer in the margin of the editor; button 0 only moves it.
        function point(x: real, y: real, button: int): string {
            const margin = pane("EditorPane").margin;
            if (button)
                mouse.mouseClick(margin, x, y, button);
            else
                mouse.mouseMove(margin, x, y);
            return JSON.stringify({hovered: margin.hovered?.label ?? "", contentY: margin.view.contentY});
        }

        function assistantScope(): string {
            const dock = pane("Dock");
            return window.dockKind + " " + (dock.panel(dock.assistant)?.scope ?? "");
        }

        // The name of the structure pointed at, clicked where it stands.
        function clickLabel(): void {
            const label = named(pane("EditorPane").margin, "structureLabel");
            mouse.mouseMove(label, label.width / 2, label.height / 2);
            mouse.mouseClick(label, label.width / 2, label.height / 2);
        }

        // A click in the source, right where the cursor already is.
        function clickCursor(): void {
            const field = pane("EditorPane").textField;
            const at = field.cursorRectangle;
            mouse.mouseClick(field, at.x, at.y + at.height / 2);
        }

        // A slide of several parts: what is shown, and its rows of the structure.
        function parts(): string {
            const tree = pane("StructurePane");
            const preview = pane("PreviewPane");
            const at = tree.indexOfSelection();
            return JSON.stringify({part: window.currentPart, step: preview.step, image: preview.image,
                cursor: at < 0 ? "" : tree.rows[at].title,
                rows: tree.rows.filter(row => row.kind === "part").map(row => ({title: row.title,
                    selected: tree.isSelected(row),
                    thumb: preview.backend.thumbs[row.doc]?.[row.slide.hash]?.[row.part] ?? ""})),
                whole: tree.rows.filter(row => row.kind === "slide" && row.node?.parts?.length)
                    .map(row => ({title: row.title, selected: tree.isSelected(row), open: row.open}))});
        }
        function unfold(title: string): void {
            window.toggle(pane("StructurePane").rows.find(row => row.title === title));
        }
        function walk(step: int): void {
            window.walk(step, false);
        }
        function dropOn(from: string, to: string, ratio: real): void {
            const tree = pane("StructurePane");
            select(from, "single");
            tree.dragDoc = window.doc;
            tree.dragIds = window.selection.slice();
            const index = tree.rows.findIndex(row => row.title === to);
            tree.showRow(index);
            const item = tree.viewOf(index).itemAt(index);
            tree.dragTo(item.mapToItem(tree, 60, item.height * ratio), false);
            tree.drop(false);
        }

        function cursor(position: int): void {
            pane("EditorPane").textField.cursorPosition = position;
        }

        function keyWith(code: int, modifiers: int): void {
            mouse.keyClick(code, modifiers);
        }

        // The focus is on the pane or on something inside it.
        function keyboardIn(name: string): bool {
            let item = window.contentItem.Window.window.activeFocusItem;
            while (item && item !== pane(name))
                item = item.parent;
            return !!item;
        }

        function hasKeyboard(name: string): bool {
            return pane(name).activeFocus;
        }

        function key(code: int): void {
            mouse.keyClick(code);
        }

        function type(text: string): void {
            pane("EditorPane").insert(text);
        }

        // How often the TextEdit reported its text, from the first call of this.
        function textSignals(): int {
            watched.target = pane("EditorPane").textField;
            return shell.textReports;
        }
        function painted(line: int): string {
            return JSON.stringify(pane("EditorPane").painted(line));
        }

        // Replace `count` lines of the buffer from `first` by the JSON string `text`.
        function edit(first: int, count: int, text: string): void {
            const editor = pane("EditorPane");
            const field = find(editor, "QQuickTextEdit");
            const starts = editor.lineStarts;
            const from = first < starts.length ? starts[first] : field.length;
            field.remove(from, first + count < starts.length ? starts[first + count] : field.length);
            field.insert(from, JSON.parse(text));
        }

        // The same calls the pointer handlers make, at a height inside the target row.
        function drag(from: string, to: string, ratio: real, copy: bool): void {
            const tree = pane("StructurePane");
            select(from, "single");
            tree.dragDoc = window.doc;
            tree.dragIds = window.selection.slice();
            const index = tree.rows.findIndex(row => row.title === to);
            tree.showRow(index);
            const item = tree.viewOf(index).itemAt(index);
            tree.dragTo(item.mapToItem(tree, 60, item.height * ratio), false);
            tree.drop(copy);
        }

        // The Overview columns: what each shows and how far it and the board are scrolled.
        function columns(): string {
            const tree = named(window.contentItem, "overview");
            return JSON.stringify({board: tree.board.contentX, width: tree.board.width,
                content: tree.board.contentWidth, views: tree.views().map(view => ({
                    title: tree.rows[view.head]?.title ?? "", x: view.parent.parent.x, width: view.width,
                    heading: tree.rows[view.head]?.heading ?? "", detail: window.documentPath(tree.rows[view.head]?.doc ?? ""), slides: tree.rows[view.head]?.slides ?? null,
                    active: named(view, "activeColumn").visible,
                    y: Math.round(view.view.contentY - view.view.originY),
                    rows: tree.rows.slice(view.first, view.first + view.count).map(row => row.title)}))});
        }

        // Where a row is in the window, by its title and the column that holds it.
        function rowPoint(document: string, title: string, ratio: real): var {
            const tree = named(window.contentItem, "overview");
            const head = tree.rows.findIndex(row => row.column
                && [row.title, row.detail, window.documentPath(row.doc)].includes(document));
            const index = title === document ? head
                : tree.rows.findIndex((row, at) => at >= head && row.title === title);
            tree.showRow(index);
            const item = tree.viewOf(index).itemAt(index);
            // A thumbnail may be narrower than where a row is otherwise pressed.
            return item.mapToItem(window.contentItem, Math.min(120, item.width / 2), item.height * ratio);
        }

        function pressRow(document: string, title: string, right: bool): void {
            const at = rowPoint(document, title, 0.5);
            mouse.mouseClick(window.contentItem, at.x, at.y, right ? Qt.RightButton : Qt.LeftButton);
        }

        // A double click in Overview, on the title or on the thumbnail of a row.
        function doubleRow(document: string, title: string, onName: bool): void {
            const tree = named(window.contentItem, "overview");
            const at = rowPoint(document, title, 0.5);
            const column = tree.mapToItem(window.contentItem, 0, 0);
            const point = onName ? at.x - 60 : at.x + 40;
            mouse.mouseDoubleClickSequence(window.contentItem, point, at.y);
        }

        // One click on the title of a row in Overview.
        function clickRowName(document: string, title: string): void {
            const at = rowPoint(document, title, 0.5);
            mouse.mouseClick(window.contentItem, at.x - 60, at.y);
        }

        // What the editor shows of a file that is gone, and which pane is up.
        function workState(): string {
            const editor = pane("EditorPane");
            return JSON.stringify({gone: editor.gone ? editor.gone.recovery : null, overview: window.overview,
                renaming: named(window.contentItem, "overview").renaming !== null,
                focused: keyboardIn("EditorPane")});
        }

        // A drag by the pointer itself, held by the column it starts in.
        function pointerDrag(document: string, title: string, to: string, target: string, ratio: real): void {
            const from = rowPoint(document, title, 0.5);
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y + 4, -1, Qt.LeftButton);
            const end = rowPoint(to, target, ratio);
            mouse.mouseMove(window.contentItem, end.x, end.y, -1, Qt.LeftButton);
            mouse.mouseRelease(window.contentItem, end.x, end.y);
        }

        // Structural editing in Overview, by real pointer and key events.
        function pressWith(document: string, title: string, modifiers: int): void {
            const at = rowPoint(document, title, 0.5);
            mouse.mouseClick(window.contentItem, at.x, at.y, Qt.LeftButton, modifiers);
        }
        // Pressed on a row and moved over another, the button still held.
        function dragHold(document: string, title: string, to: string, target: string, ratio: real): void {
            const from = rowPoint(document, title, 0.5);
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y + 4, -1, Qt.LeftButton);
            shell.held = rowPoint(to, target, ratio);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
        }
        // Held near the foot of a column, where it scrolls by itself.
        function dragFoot(document: string, title: string): void {
            const from = rowPoint(document, title, 0.5);
            const tree = named(window.contentItem, "overview");
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y + 4, -1, Qt.LeftButton);
            shell.held = tree.mapToItem(window.contentItem, from.x - tree.mapToItem(window.contentItem, 0, 0).x,
                tree.height - 12);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
        }
        function release(modifiers: int): void {
            mouse.mouseRelease(window.contentItem, held.x, held.y, Qt.LeftButton, modifiers);
        }
        function keyDown(code: int): void { mouse.keyPress(code); }
        function keyUp(code: int): void { mouse.keyRelease(code); }
        function foldRow(document: string, title: string): void {
            const tree = named(window.contentItem, "overview");
            const head = tree.rows.findIndex(row => row.column && row.title === document);
            window.toggle(tree.rows.find((row, at) => at > head && row.title === title));
        }
        function structure(): string {
            const tree = named(window.contentItem, "overview");
            const titles = ids => ids.map(id => tree.rows.find(row => row.doc === window.doc && row.id === id)?.title ?? id);
            const lines = [];
            const visit = item => {
                if (item.objectName === "insertionLine" && item.visible)
                    lines.push(item);
                for (const child of item.children)
                    visit(child);
            };
            visit(tree);
            return JSON.stringify({selected: titles(window.selection), covered: titles(Object.keys(tree.covered)),
                cut: titles(window.cutIds), dragging: tree.dragging, lines: lines.length,
                label: tree.dragging ? named(tree, "dragLabel").text : "",
                line: tree.dragging && tree.lineIndex >= 0 && !tree.dropProblem
                    ? [tree.rows[tree.lineIndex].title, tree.lineBelow, tree.lineDepth - 2] : null});
        }
        // What the context menu of the selection offers.
        function menuEntries(): string {
            return JSON.stringify(named(window.contentItem, "overview").menuEntries()
                .map(entry => entry.separator ? "-" : entry.text));
        }
        function systemClipboard(): string {
            return Quickshell.clipboardText;
        }

        // The entries of the project panel, and a click on the one named.
        function projectItems(): var {
            const found = [];
            const visit = item => {
                if (item.objectName === "projectEntry" && item.visible)
                    found.push(item);
                for (const child of item.children)
                    visit(child);
            };
            visit(named(window.contentItem, "projectPane"));
            return found.sort((a, b) => a.index - b.index);
        }
        function project(): string {
            return JSON.stringify(projectItems().map(item => [item.entry.label, item.entry.slides, item.current]));
        }
        function chooseEntry(label: string): bool {
            const found = projectItems().find(item => item.entry.label === label);
            if (found)
                mouse.mouseClick(found);
            return !!found;
        }

        // How far the tree of Edit mode is scrolled, after moving it by `step`.
        function treeScroll(step: int): int {
            const view = pane("StructurePane").views()[0];
            view.scrollBy(step);
            return Math.round(view.position());
        }

        function wheel(document: string, x: int, y: int): void {
            const tree = named(window.contentItem, "overview");
            const view = tree.views().find(view => tree.rows[view.head]?.title === document);
            mouse.mouseWheel(view, 100, 150, x, y);
        }

        function complete(text: string): string {
            const editor = pane("EditorPane");
            editor.insert(text);
            editor.complete(false);
            return JSON.stringify(editor.completions.map(item => item.label));
        }

        function accept(index: int): void {
            pane("EditorPane").accept(index);
        }

        function replaceAll(find: string, replacement: string): void {
            const editor = pane("EditorPane");
            editor.findText = find;
            editor.replaceText = replacement;
            editor.replaceAll();
        }

        function resource(path: string): void {
            pane("EditorPane").insertResource(path);
        }

        // What the assistant does after a provider answer, without any provider.
        function propose(text: string): void {
            window.assistantContext("slide", context => {
                const assistant = pane("WorkbenchAssistant");
                assistant.target = {doc: context.doc, start: context.start, base: context.text, title: context.title};
                window.review(Object.assign({text}, assistant.target), () => {});
                pane("ReviewDialog").close(true);
            });
        }

        // A question about the selected text, then an answer as a provider would give it.
        function askSelection(): void {
            const dock = pane("Dock");
            const assistant = dock.panel(dock.assistant);
            assistant.scope = "selection";
            assistant.requested("Rewrite", "", [], "");
        }

        function answerSelection(replacement: string): string {
            const dock = pane("Dock");
            const assistant = dock.panel(dock.assistant);
            const source = assistant.target;
            assistant.received({answer: "ok", replacement});
            return JSON.stringify({source, proposal: assistant.proposal});
        }

        function undo(redo: bool): void {
            window.undo(redo);
        }

        function set(name: string, value: string): void {
            window[name] = JSON.parse(value);
        }

        function ask(text: string): void {
            const dock = pane("Dock");
            const assistant = dock.panel(dock.assistant);
            assistant.turnCompleted.connect(answer => reply = answer);
            assistant.suggestInstruction(text);
            assistant.send();
        }

        function dockState(): var {
            const dock = pane("Dock");
            return {open: window.dockOpen, maximized: window.dockMaximized, kind: window.dockKind,
                height: dock.height, header: dock.headerHeight, assistant: dock.assistant,
                draft: dock.panel(dock.assistant)?.draft ?? "",
                waiting: dock.panel(dock.assistant)?.waiting === true,
                terminals: dock.terminalSessions.length,
                selected: dock.terminals?.selected?.title ?? "",
                pid: dock.terminals?.selected?.terminal.session.getShellPID() ?? 0};
        }

        function layoutState(): var {
            const frame = find(window.contentItem, "PreviewPane");
            const resources = find(window.contentItem, "ResourcePane");
            const editor = find(window.contentItem, "EditorPane");
            const overview = named(window.contentItem, "overview");
            const slide = named(frame, "slideFrame");
            const top = item => item.mapToItem(window.contentItem, 0, 0);
            return {editor: editor.visible ? editor.height : 0, resources: resources.visible ? resources.height : 0,
                preview: frame.visible ? frame.height : 0, overview: overview.visible ? overview.width : 0,
                frameWidth: slide.width, frameHeight: slide.height,
                areaWidth: slide.parent.width, areaHeight: slide.parent.height, ratio: slide.ratio,
                // Room left above the slide and under its controls.
                above: slide.mapToItem(slide.parent.parent, 0, 0).y,
                below: slide.parent.parent.height - named(frame, "slideControls").y
                    - named(frame, "slideControls").height,
                slideBottom: slide.mapToItem(window.contentItem, 0, slide.height).y,
                controlsTop: top(named(frame, "slideControls")).y,
                // Where the panes are: the editor over the slide, Resources over the dock.
                editorAt: [top(editor).x, top(editor).y], previewAt: [top(frame).x, top(frame).y],
                resourcesAt: [top(resources).x, top(resources).y],
                dockAt: [top(pane("Dock")).x, top(pane("Dock")).y]};
        }

        function compose(text: string): void {
            const dock = pane("Dock");
            dock.panel(dock.assistant).suggestInstruction(text);
        }

        function newAssistant(): void { pane("Dock").newAssistant(); }
        function newTerminal(): void { pane("Dock").newTerminal(); }
        function showAssistant(key: int): void { pane("Dock").show("assistant", key); }
        function showTerminal(index: int): void {
            const dock = pane("Dock");
            dock.show("terminal", dock.terminalSessions[index]);
        }
        function showLog(): void { window.showRenderLog(); }
        // The Tools button: its dot, what it says, and where it and the switch are.
        function toolsButton(): string {
            const dot = named(window.contentItem, "toolsIndicator");
            const button = dot.parent;
            const place = item => [item.mapToItem(window.contentItem, 0, 0).x,
                item.mapToItem(window.contentItem, 0, 0).y, item.width, item.height];
            return JSON.stringify({dot: dot.visible ? dot.color.toString() : "", tooltip: button.tooltip,
                button: place(button), mode: place(named(window.contentItem, "modeSwitch"))});
        }
        function diagnosticsState(): var {
            const item = pane("Diagnostics");
            const at = item.mapToItem(window.contentItem, 0, 0);
            const counts = name => {
                const row = named(item, name);
                return [row.errors, row.warnings];
            };
            // The right edge of what the header shows, to tell it fits.
            const edges = ["Render log", "Errors", "Clear the errors"].map(label => control(item, label))
                .filter(tab => tab).map(tab => tab.mapToItem(item, tab.width, 0).x);
            return {visible: item.visible, kind: window.diagnosticsKind, x: at.x, y: at.y, width: item.width,
                height: item.height, bottom: window.contentItem.height - at.y - item.height, edges,
                log: counts("logCounts"), errors: counts("errorCounts")};
        }
        // A log as q2 would give it, and a failure as the application would record it.
        function fakeLog(state: string, log: string): void {
            pane("StructurePane").backend.patch("renders", window.doc, {state, log: JSON.parse(log)});
        }
        function report(message: string, severity: string): void { window.report(message, severity); }
        function closeAssistant(key: int): void { pane("Dock").closeAssistant(key); }
        function closeTerminal(index: int): void {
            const dock = pane("Dock");
            dock.terminals.close(dock.terminalSessions[index]);
        }
        function toggleDock(): void { window.toggleDock(); }
        function maximizeDock(value: bool): void {
            if (window.dockMaximized !== value)
                window.maximizePane("dock");
        }
        function foldPane(name: string): void { window.foldPane(name); }
        function maximizePane(name: string): void { window.maximizePane(name); }
        // Marks the panes and sessions, then tells which of them are still the same objects.
        function mark(): void {
            shell.marked = ["StructurePane", "EditorPane", "PreviewPane", "ResourcePane", "Dock"].map(pane)
                .concat([named(window.contentItem, "overview"), pane("Dock").panel(pane("Dock").assistant),
                    pane("Dock").terminals?.selected ?? window, pane("Diagnostics")]);
        }
        function same(): bool {
            const now = ["StructurePane", "EditorPane", "PreviewPane", "ResourcePane", "Dock"].map(pane)
                .concat([named(window.contentItem, "overview"), pane("Dock").panel(pane("Dock").assistant),
                    pane("Dock").terminals?.selected ?? window, pane("Diagnostics")]);
            return now.length === shell.marked.length && now.every((item, at) => item === shell.marked[at]);
        }
        function shellText(text: string): void { pane("Dock").terminals.selected.terminal.session.sendText(text); }

        function grab(path: string): void {
            window.contentItem.children.find(item => item.objectName === "surface").grabToImage(result => result.saveToFile(path));
        }
    }
}
