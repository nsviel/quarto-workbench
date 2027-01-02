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
    property var wheelInput: null
    property string reply: ""
    property var extensionInvalidations: []
    Connections {
        id: extensionEvents
        target: null
        function onMessage(event: var) {
            if (event.type === "extensionInvalidated")
                shell.extensionInvalidations = shell.extensionInvalidations.concat([event.doc]);
        }
    }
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
                view.view.forceLayout?.();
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
                        cells.push({title: item.row.title, number: named(item, "sheetSlideNumber").text, doc: item.row.doc.split("/").slice(-2)[0],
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
            const found = rowItem(document, title);
            const board = named(window.contentItem, "overview");
            const sheet = board.viewOf(found.index);
            mouse.mouseClick(window.contentItem, sheet.mapToItem(window.contentItem, sheet.margin + 14, 0).x,
                found.item.mapToItem(window.contentItem, 0, sheet.groupHeight / 2).y);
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
        // The button of the description of a block, then what the dialog holds.
        function describe(document: string, title: string): void {
            const found = rowItem(document, title);
            mouse.mouseClick(named(found.item, "editDescription"));
        }
        // A double click on the block itself: on its segment, or on the description under its title.
        function doubleDescription(document: string, title: string): void {
            const item = rowItem(document, title).item;
            const timeline = named(window.contentItem, "overview").timelined;
            const at = item.mapToItem(window.contentItem, Math.min(timeline ? 12 : 60, item.width / 2),
                timeline ? item.height / 2 : item.height - 6);
            mouse.mouseDoubleClickSequence(window.contentItem, at.x, at.y);
        }
        // What is written of the blocks on screen.
        function blockTexts(): string {
            const board = named(window.contentItem, "overview");
            const found = [];
            const visit = item => {
                if (item.objectName === "timelineBlock" && item.row)
                    found.push({title: item.title, count: named(item, "segmentCount").text,
                        about: named(item, "segmentAbout").text, x: Math.round(item.x), width: item.width});
                else if (item.objectName === "sheetGroup" && item.visible)
                    found.push({title: item.title, count: item.count,
                        about: named(item, "blockDescription").text});
                item.children.forEach(visit);
            };
            board.views().forEach(visit);
            return JSON.stringify(found);
        }
        // The Timeline as laid out: its scale, its scroll and each track with its cells and blocks.
        function timelineState(): string {
            const board = named(window.contentItem, "overview");
            const line = named(board, "timeline");
            if (!line?.visible)
                return "null";
            const x = item => Math.round(item.mapToItem(line, 0, 0).x);
            const tracks = [], marks = [];
            const visit = item => {
                if (item.objectName === "rulerLabel" && item.parent.visible)
                    marks.push([item.text, x(item.parent)]);
                if (item.objectName === "track") {
                    const cells = [], blocks = [], insertions = [];
                    const inside = child => {
                        if (child.objectName === "insertionLine" && child.visible)
                            insertions.push({x: x(child), width: child.width, height: child.height});
                        if (child.objectName === "timelineCell" && child.row) {
                            const image = named(child, "thumbnail");
                            cells.push({title: child.row.title, number: child.row.number,
                                label: named(child, "slidePlace").text, x: x(child),
                                y: Math.round(child.mapToItem(line, 0, 0).y),
                                width: child.width, height: child.height, border: child.border.width, ground: String(child.ground),
                                separator: named(child, "slideSeparator").width, selected: child.selected, hidden: !!child.row.node?.hidden,
                                quiz: !!child.row.node?.quiz,
                                pictured: named(child, "thumbnail").visible,
                                ready: image.status === Image.Ready,
                                image: [image.paintedWidth, image.paintedHeight,
                                    image.implicitWidth, image.implicitHeight],
                                untimed: child.untimed, highlightCovered: child.highlightCovered});
                        }
                        if (child.objectName === "timelineBlock" && child.row)
                            blocks.push({title: child.title, x: x(child), width: child.width,
                                height: child.height, fill: String(named(child, "blockHeaderFill").color),
                                boundary: named(child, "blockBoundary").width, boundaryHeight: named(child, "blockBoundary").height,
                                border: named(child, "blockSelectionOutline").visible ? named(child, "blockSelectionOutline").border.width : 0,
                                selected: child.selected});
                        child.children.forEach(inside);
                    };
                    inside(item);
                    tracks.push({title: item.header.title, count: item.header.count, active: item.active,
                        header: x(item.header), y: Math.round(item.y), height: item.height,
                        total: item.plan.total, target: item.plan.target,
                        issues: item.plan.issues, summary: named(item, "trackBudget").text,
                        insertions,
                        cells: cells.sort((a, b) => a.x - b.x), blocks: blocks.sort((a, b) => a.x - b.x)});
                }
                item.children.forEach(visit);
            };
            visit(line);
            return JSON.stringify({unit: line.unit, scrollX: line.scrollX, scrollY: line.scrollY,
                headerWidth: line.headerWidth, width: line.width, content: line.contentWidth,
                bodyHeight: line.bodyHeight, contentHeight: line.contentHeight, longest: line.longest,
                draft: line.resizeDraft?.seconds ?? null, dragging: board.dragging,
                tracks: tracks.sort((a, b) => a.y - b.y), marks: marks.sort((a, b) => a[1] - b[1])});
        }
        function timelinePoolReuse(): string {
            const line = named(window.contentItem, "timeline");
            const track = named(line, "track");
            const pool = () => {
                const cells = [];
                const visit = item => {
                    if (item.objectName === "timelineCell")
                        cells.push(item);
                    item.children.forEach(visit);
                };
                visit(track);
                return cells;
            };
            line.restore({x: 0, y: 0});
            line.zoomTo(160);
            const before = pool();
            line.zoomTo(60);
            const after = pool();
            return JSON.stringify({before: before.length, after: after.length,
                retained: before.filter(item => after.includes(item)).length});
        }
        function timelineThumbnailZoom(): string {
            const line = named(window.contentItem, "timeline");
            const ready = [];
            const visit = item => {
                if (item.objectName === "timelineCell" && item.thumbnailPriority < 2
                        && named(item, "thumbnail").status === Image.Ready)
                    ready.push({item, source: item.admittedThumbnail});
                item.children.forEach(visit);
            };
            visit(line);
            mouse.mouseWheel(line, line.headerWidth + 100, line.rulerHeight + 30,
                0, 120, Qt.NoButton, Qt.ControlModifier);
            const retained = ready.filter(entry => entry.item?.pictured
                && entry.item.admittedThumbnail === entry.source);
            return JSON.stringify({retained: retained.length, requested: line.thumbnailRows().length});
        }
        function timelineDensityWheel(document: string, title: string): string {
            const line = named(window.contentItem, "timeline");
            const before = rowItem(document, title).item.pictured;
            timelineWheel(400, 120, Qt.ControlModifier);
            const after = rowItem(document, title).item.pictured;
            return JSON.stringify({before, after, unit: line.unit});
        }

        function doubleDuration(document: string, title: string): bool {
            const label = rowItem(document, title).item?.durationLabel;
            if (!label?.visible)
                return false;
            const at = label.mapToItem(window.contentItem, label.width / 2, label.height / 2);
            mouse.mouseDoubleClickSequence(window.contentItem, at.x, at.y);
            return true;
        }

        function resizeBlockHold(document: string, title: string, dx: real, fromBottom: bool): string {
            const line = named(window.contentItem, "timeline");
            const header = rowItem(document, title).item;
            if (!header)
                return "";
            const boundary = named(header, "blockBoundary");
            const at = boundary.mapToItem(window.contentItem, boundary.width,
                fromBottom ? boundary.height - 2 : header.height / 2);
            mouse.mouseMove(window.contentItem, at.x, at.y);
            const handle = named(line, "durationHandle");
            const target = handle.visible ? line.pane.rows[handle.at].title : "";
            if (target !== title)
                return target;
            mouse.mousePress(window.contentItem, at.x, at.y);
            shell.held = Qt.point(at.x + dx, at.y);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
            return target;
        }

        // A wheel notch over the lane of the timeline.
        function timelineWheel(x: int, delta: int, modifiers: int): void {
            const line = named(named(window.contentItem, "overview"), "timeline");
            mouse.mouseWheel(line, line.headerWidth + x, line.rulerHeight + 30, 0, delta, Qt.NoButton, modifiers);
        }
        function timelinePointerAt(region: string, modifiers: int, click: bool): string {
            const line = named(window.contentItem, "timeline");
            const track = named(line, "track");
            const item = region === "slide" ? named(track, "timelineCell")
                : region === "block" ? named(track, "timelineBlock")
                : region === "scrollbar" ? named(line, "timelineHorizontalBar")
                : region === "ruler" ? named(line, "ruler")
                : track;
            const x = region === "empty" ? line.width - 30 : item.width / 2;
            const y = item.height / 2;
            const point = item.mapToItem(line, x, y);
            const row = line.pane.rows[line.indexAt(point.x, point.y)];
            mouse.mouseMove(line, point.x, point.y);
            const anchor = named(line, "timelineHintAnchor");
            const tip = Array.from(anchor.data).find(child => child.opened !== undefined);
            if (region === "slide" || region === "block")
                mouse.tryVerify(() => tip.opened, 2000);
            const popup = tip.contentItem.parent;
            const spot = popup.mapFromItem(line, point.x, point.y);
            const hint = tip.opened;
            const overTooltip = hint && popup.contains(spot);
            if (click) {
                const previouslySelected = line.pane.isSelected(row);
                mouse.mouseClick(line, point.x, point.y);
                return JSON.stringify({hint, overTooltip, previouslySelected, selected: line.pane.isSelected(row)});
            }
            const before = line.unit;
            const scroll = line.scrollX;
            mouse.mouseWheel(line, point.x, point.y, 0, modifiers === Qt.ShiftModifier ? -120 : 120,
                Qt.NoButton, modifiers);
            return JSON.stringify({row: row?.title ?? "", hint, overTooltip,
                barShown: region === "scrollbar" && item.visible && item.size < 1,
                before, after: line.unit, scroll, afterScroll: line.scrollX});
        }
        function previewWheel(x: int, y: int, count: int, modifiers: int): void {
            const frame = named(pane("PreviewPane"), "slideFrame");
            for (let index = 0; index < count; index++)
                mouse.mouseWheel(frame, frame.width / 2, frame.height / 2, x, y, Qt.NoButton, modifiers);
        }
        function wheelSequence(surface: string, deltas: string, spacing: int): string {
            const preview = pane("PreviewPane");
            const timeline = surface === "timeline";
            const view = timeline ? named(window.contentItem, "timeline") : named(preview, "slideFrame");
            const x = timeline ? view.headerWidth + 100 : view.width / 2;
            const y = timeline ? view.rulerHeight + 30 : view.height / 2;
            return JSON.stringify(JSON.parse(deltas).map((delta, index) => {
                if (index && spacing)
                    mouse.wait(spacing);
                mouse.mouseWheel(view, x, y, 0, delta);
                return [window.previewNode()?.title ?? "", preview.fragment];
            }));
        }
        function nativeWheel(surface: string, pixel: int, angle: int, phase: string, modifiers: int): string {
            const preview = pane("PreviewPane");
            const timeline = surface === "timeline";
            const structure = surface === "tree" ? pane("StructurePane") : named(window.contentItem, "overview");
            const view = timeline ? named(structure, "timeline")
                : surface === "preview" ? named(preview, "slideFrame") : structure.views()[0];
            const point = timeline ? Qt.point(view.headerWidth + 100, view.rulerHeight + 30)
                : Qt.point(view.width / 2, view.height / 2);
            if (!shell.wheelInput)
                shell.wheelInput = Qt.createQmlObject("import QwbWheelTest; WheelInput {}", shell, "testWheelInput");
            shell.wheelInput.send(view, point, Qt.point(0, pixel), Qt.point(0, angle), Qt[phase], modifiers);
            return JSON.stringify({slide: window.previewNode()?.title ?? "",
                unit: view.unit, scroll: view.position?.()});
        }
        function wheelPacket(surface: string, x: int, y: int, angle: int, modifiers: int, device: string): string {
            // QtTest's mouseWheel takes angle deltas only. Exercise the same handlers with pixels.
            const event = {modifiers, phase: Qt.NoScrollPhase,
                pixelDelta: Qt.point(x, y), angleDelta: Qt.point(0, angle),
                device: device ? {type: PointerDevice[device]} : undefined};
            const line = named(window.contentItem, "timeline");
            const preview = pane("PreviewPane");
            if (surface === "preview") {
                preview.browseWheel(event);
                return JSON.stringify([window.previewNode()?.title ?? "", preview.wheelRemainder]);
            }
            if (surface === "timeline" || surface === "fitted") {
                event.x = line.headerWidth + 100;
                line.routeWheel(event);
                if (surface === "fitted")
                    return JSON.stringify([window.previewNode()?.title ?? "", preview.wheelRemainder]);
                if (!event.accepted)
                    line.wheel(event);
                return JSON.stringify({unit: line.unit, x: line.scrollX, y: line.scrollY});
            }
            const structure = surface === "tree" ? pane("StructurePane") : named(window.contentItem, "overview");
            const view = surface === "tree" ? structure.views()[0]
                : structure.views().find(column => structure.rows[column.head]?.title === surface);
            const before = view.position();
            const boardBefore = structure.board.contentX;
            view.wheel(event);
            return JSON.stringify({before, after: view.position(),
                across: structure.board.contentX - boardBefore});
        }
        function previewTouch(delta: int, angle: int, phase: string): void {
            pane("PreviewPane").browseWheel({modifiers: Qt.NoModifier, phase: Qt["Scroll" + phase],
                pixelDelta: Qt.point(0, delta), angleDelta: Qt.point(0, angle), device: {type: PointerDevice.TouchPad}});
        }
        function previewState(): string {
            const preview = pane("PreviewPane");
            return JSON.stringify({visible: preview.visible, height: preview.height,
                width: preview.width, detail: preview.detail, number: named(preview, "slideNumber").text, maximized: preview.maximized,
                slide: preview.slide?.hash ?? "", image: preview.image.split("/").pop(),
                fragment: preview.fragment, fragments: preview.fragments, capturedFragment: preview.exact?.fragment ?? -1,
                board: named(window.contentItem, "overview").visible,
                boardHeight: named(window.contentItem, "overview").height});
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
        function openFilter(): void {
            const button = named(window.contentItem, "presentationFilter");
            if (!button.popup.opened)
                mouse.mouseClick(button);
            mouse.tryVerify(() => button.popup.opened, 2000);
            mouse.wait(20);
        }
        function closeFilter(): void { named(window.contentItem, "presentationFilter").popup.close(); }
        function toggleDisplayed(document: string): void {
            openFilter();
            const item = filterEntries().find(entry => entry.entry.name === document);
            const color = String(item.background.color);
            const icon = named(item, "displayToggle");
            mouse.mouseMove(icon, icon.width / 2, icon.height / 2);
            if (String(item.background.color) !== color)
                throw new Error("Presentation row changes background on icon hover");
            mouse.mouseClick(item, item.width / 2, item.height / 2);
            closeFilter();
        }
        function shownState(): string {
            openFilter();
            const filter = named(window.contentItem, "presentationFilter");
            const result = JSON.stringify({entries: filterEntries().map(item =>
                    [item.entry.name, item.entry.shown, item.current]),
                count: named(filter.popup.contentItem, "filterHeader").summary,
                nothing: named(named(window.contentItem, "overview"), "nothingShown").visible});
            closeFilter();
            return result;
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
            return JSON.stringify({segments: ["modeTimeline", "modeContactSheet"].map(x),
                toolbar: ["presentationFilter", "timelineZoomOut", "timelineZoom", "timelineZoomIn", "timelineFit"].map(x),
                title: Math.round(named(named(window.contentItem, "overview"), "structureHeader")
                    .mapToItem(window.contentItem, 0, 0).x),
                resources: named(named(window.contentItem, "resourcesHeader"), "headerDetail").text});
        }
        // The refinements of the rows drawn by the Structure view of the mode shown.
        function structureLook(): string {
            const board = named(window.contentItem, "tree");
            const views = [board];
            const found = [];
            for (const view of views) {
                for (let i = view.first; i < view.first + view.count; ++i) {
                    const item = view.view.itemAtIndex(i - view.first);
                    if (!item)
                        continue;
                    const number = named(item, "rowNumber"), label = named(item, "rowLabel");
                    const highlight = named(item, "rowHighlight");
                    const ground = named(board.pane, "structureGround");
                    found.push({title: item.row.title, kind: item.row.kind, height: item.height,
                        label: label.text, indent: highlight.x, depth: item.depth,
                        number: number.visible ? number.text : "",
                        beside: number.visible && item.height < 40 && number.x >= label.x + label.width,
                        below: !number.visible || item.height < 40 || number.y >= label.y + (label.height + label.contentHeight) / 2 - 1
                            && number.y + number.height <= item.height,
                        joined: named(item, "rowJoin").visible,
                        ground: String(ground.color),
                        selectedFill: item.selected ? String(highlight.color) : "",
                        radius: highlight.radius, inset: highlight.x > 0 && highlight.width < item.width,
                        bold: label.font.bold});
                }
            }
            return JSON.stringify(found);
        }
        // The counts written on the headers, of the tracks or of the columns, and on the blocks.
        function indicators(): string {
            const board = named(window.contentItem, "overview");
            const heads = [], blocks = [];
            const visit = item => {
                if (item.objectName === "trackHeader")
                    heads.push(item.count);
                else if (item.objectName === "columnCount" && item.parent.visible)
                    heads.push(item.text);
                else if (item.objectName === "timelineBlock" && item.row)
                    blocks.push([item.title, named(item, "segmentCount").text]);
                else if (item.objectName === "sheetGroup" && item.visible)
                    blocks.push([item.title, item.count]);
                item.children.forEach(visit);
            };
            board.views().forEach(visit);
            // The counts kept on the trees they were read from, not yet asked for again.
            const kept = Object.keys(board.backend.trees).filter(path => board.backend.trees[path].stats)
                .map(path => path.split("/").slice(-2)[0]).sort();
            const decks = board.app.displayed.map(item => {
                const data = board.backend.trees[item.path];
                const render = board.app.renderNumbering(item.path);
                return {rendered: render?.slides ?? null, source: data?.stats?.visible,
                    hidden: data?.stats?.hidden};
            });
            return JSON.stringify({heads, blocks, kept, decks});
        }
        // The pictures of the rows on screen: how many there should be, and how many are shown.
        function pictures(): string {
            const board = named(window.contentItem, "overview");
            const result = {rows: 0, ready: 0, sources: []};
            for (const view of board.views()) {
                const range = !view.visibleRows && view.onScreen ? view.visibleRange() : null;
                const rows = view.visibleRows ? view.visibleRows() : [];
                for (let i = range?.first ?? 0; range && i <= range.last; ++i)
                    rows.push(i);
                for (const i of rows) {
                    const item = board.rows[i]?.slide ? view.itemAt(i) : null;
                    const image = item ? named(item, "thumbnail") : null;
                    if (!image || !image.visible || !image.parent.visible)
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
            if (view.visibleRows)
                view.restore({x: fraction * view.contentWidth, y: 0});
            else
                view.restore(fraction * view.view.contentHeight);
        }

        function controlGeometry(label: string): string {
            const item = control(window.contentItem, label);
            if (!item || !item.enabled || item.width <= 0 || item.height <= 0)
                return "";
            const at = item.mapToItem(window.contentItem, 0, 0);
            return JSON.stringify([at.x, at.y, item.width, item.height]);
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
            const header = named(pane_, "resourcesHeader");
            const tree = named(pane_, "resourceTree");
            return JSON.stringify({current: pane_.current, selected: pane_.selected, details: viewer.details,
                header: [header.title, header.detail, header.summary, header.actions.length],
                rows: pane_.rows.map(row => row.path),
                shown: viewer.shown, textual: viewer.textual, width: viewer.width, height: viewer.height,
                tree: tree.width, treeHeight: tree.height, viewerTop: viewer.y, columns: pane_.columns,
                bands: pane_.bands.map(band => band.map(item => item.name)), split: window.resourceBrowserShare,
                rowHeight: pane_.rowHeight});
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
            const index = pane_.bands.findIndex(band => band.some(item => item.name === row));
            const column = pane_.bands[index].findIndex(item => item.name === row);
            tree.positionViewAtIndex(index, ListView.Contain);
            const band = tree.itemAtIndex(index);
            const x = pane_.bands[index][column].kind === "directory"
                ? tree.width - 12 : column * tree.cellWidth + 8;
            const at = band.mapToItem(tree.parent, x, band.height / 2);
            const folder = pane_.folderAt(at.x, at.y);
            pane_.take(["file://" + encodeURI(file)], folder);
            return folder;
        }
        function resourceKey(key: int): void { pane("ResourcePane").handleKey(key); }
        function sourceMenu(): void {
            pane("EditorPane").textField.forceActiveFocus();
            mouse.keyClick(Qt.Key_F10, Qt.ShiftModifier);
        }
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
            const render = backend.renders[slide.doc];
            const start = render.numbers[slide.id][0];
            const numbers = {};
            for (const [id, pages] of Object.entries(render.numbers))
                numbers[id] = id === slide.id ? Array.from({length: count}, (_, i) => start + i)
                    : pages.map(page => page > start ? page + count - 1 : page);
            backend.patch("renders", slide.doc, Object.assign({}, render,
                {numbers, slides: render.slides + count - 1}));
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
            return JSON.stringify({window: window.contentItem.width,
                tree: size("StructurePane"),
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
                    focused: session.terminal.activeFocus, fill: String(session.terminal.fillColor),
                    scheme: session.terminal.colorScheme}))});
        }
        function signInInTerminal(provider: string): void { pane("Dock").service.login.start(provider, true); }

        function pane(name: string): var {
            return find(window.contentItem, name);
        }

        function panelMotion(name: string): string {
            const divider = named(window.contentItem, name);
            const board = named(window.contentItem, "overview");
            const preview = pane("PreviewPane");
            return JSON.stringify({progress: divider.panelProgress, moving: divider.panelMoving,
                revealed: divider.revealedWidth, preview: preview.width, board: board.width,
                boardX: board.mapToItem(window.contentItem, 0, 0).x});
        }

        // Everything the layout decides, to tell when it has stopped moving.
        function geometry(): string {
            return widths() + JSON.stringify([layoutState(), dockState(), diagnosticsState(),
                ...["structureSplitter", "toolsSplitter", "overviewAssistantSplitter"].map(panelMotion)]);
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
        function transferForRecovery(): void {
            const backend = pane("StructurePane").backend;
            const source = window.doc;
            const destination = source.replace("/CM1/", "/CM2/");
            const target = backend.trees[destination].tree.children.find(node => node.title === "Delta");
            window.operate("move", {doc: source, dstDoc: destination, target: target.id, where: "after"});
        }
        function typeAndClose(text: string): void {
            pane("EditorPane").insert(text);
            window.visible = false;
        }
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
        function foldSuffix(line: int): string {
            const item = named(window.contentItem, "fold:" + line);
            if (!item)
                return "";
            const marker = named(item, "foldEllipsis");
            const closing = named(item, "foldClosing");
            return JSON.stringify({marker: marker.text, closing: closing.text,
                afterMarker: !closing.visible || closing.x >= marker.x + marker.width,
                label: !!named(pane("EditorPane").margin, "structureLabel")});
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
            return JSON.stringify({hovered: margin.hovered?.label ?? "", contentY: margin.view.contentY,
                label: !!named(margin, "structureLabel")});
        }

        function assistantScope(): string {
            const dock = pane("Dock");
            return window.dockKind + " " + (dock.panel(dock.assistant)?.scope ?? "");
        }

        // A click in the source, right where the cursor already is.
        function clickCursor(): void {
            const field = pane("EditorPane").textField;
            const at = field.cursorRectangle;
            mouse.mouseClick(field, at.x, at.y + at.height / 2);
        }

        function qmdStructureMenu(): string {
            const editor = pane("EditorPane");
            const field = editor.textField;
            const at = field.cursorRectangle;
            mouse.mouseClick(field, at.x + 1, at.y + at.height / 2, Qt.RightButton);
            const menu = Array.from(editor.data).find(item => item.objectName === "qmdStructureMenu");
            return JSON.stringify(menu.visible ? Array.from({length: menu.count},
                (_, index) => menu.itemAt(index).text) : []);
        }

        function pickQmdStructure(index: int): void {
            const menu = Array.from(pane("EditorPane").data)
                .find(item => item.objectName === "qmdStructureMenu");
            mouse.mouseClick(menu.itemAt(index));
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

        // A row of Overview by its title and its presentation, scrolled into view.
        function rowItem(document: string, title: string): var {
            const tree = named(window.contentItem, "overview");
            const head = tree.rows.findIndex(row => row.column
                && [row.title, row.detail, window.documentPath(row.doc)].includes(document));
            const index = title === document ? head
                : tree.rows.findIndex((row, at) => at >= head && row.title === title);
            tree.showRow(index);
            return {index, item: tree.viewOf(index).itemAt(index)};
        }

        // Where a row is in the window. `ratio` is how far along it: down a column, across a track.
        function rowPoint(document: string, title: string, ratio: real): var {
            const found = rowItem(document, title);
            const item = found.item;
            const board = named(window.contentItem, "overview");
            const row = board.rows[found.index];
            // A segment of a track and a thumbnail are aimed at across.
            if (board.timelined || !row.group && !row.column)
                return item.mapToItem(window.contentItem, item.width * ratio, item.height / 2);
            // A thumbnail may be narrower than where a row is otherwise pressed.
            return item.mapToItem(window.contentItem, Math.min(120, item.width / 2), item.height * ratio);
        }

        function pressRow(document: string, title: string, right: bool): void {
            const at = rowPoint(document, title, 0.5);
            mouse.mouseClick(window.contentItem, at.x, at.y, right ? Qt.RightButton : Qt.LeftButton);
        }

        // A double click on a row of Overview.
        function doubleRow(document: string, title: string): void {
            const at = rowPoint(document, title, 0.5);
            mouse.mouseDoubleClickSequence(window.contentItem, at.x, at.y);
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
        function editorRowPoint(title: string, ratio: real): var {
            const tree = named(window.contentItem, "tree");
            if (!title)
                return tree.mapToItem(window.contentItem, tree.width / 2, tree.height - 2);
            const index = tree.pane.rows.findIndex(row => row.title === title);
            const item = tree.itemAt(index);
            return item.mapToItem(window.contentItem, item.width / 2, item.height * ratio);
        }
        function editorRowMenu(title: string): void {
            const at = editorRowPoint(title, 0.5);
            mouse.mouseClick(window.contentItem, at.x, at.y, Qt.RightButton);
        }
        function editorDragHold(title: string, target: string): void {
            const from = editorRowPoint(title, 0.5);
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y + 4, -1, Qt.LeftButton);
            shell.held = editorRowPoint(target, 0.2);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
        }
        function dragAppearance(document: string, title: string): string {
            const board = named(window.contentItem, window.overview ? "overview" : "tree");
            const preview = (window.overview ? board : board.pane).dragVisual;
            if (!preview.visible)
                return "null";
            const picture = named(preview, "dragPicture");
            const index = board.rows?.findIndex(row => row.title === title
                && window.documentPath(row.doc) === document) ?? board.pane.rows.findIndex(row => row.title === title);
            const item = window.overview ? board.viewOf(index)?.itemAt(index) : board.itemAt(index);
            const source = item?.dragHeader ?? item;
            const veil = source ? named(source, "dragSourceVeil") : null;
            const point = preview.mapToItem(window.contentItem, 0, 0);
            return JSON.stringify({snapshot: String(picture.source), picture: picture.visible ? [picture.width, picture.height] : null,
                source: source ? [source.width, source.height] : null, dimmed: !!veil?.visible,
                opacity: preview.opacity, enabled: preview.enabled,
                offset: [Math.round(point.x - held.x), Math.round(point.y - held.y)],
                size: [preview.width, preview.height]});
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
        // A slide dropped in the room after the last one of another track.
        function dragPast(document: string, title: string, to: string): void {
            const from = rowPoint(document, title, 0.5);
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y + 4, -1, Qt.LeftButton);
            const header = rowItem(to, to).item;
            const end = header.mapToItem(window.contentItem, header.width + 800, header.height / 2);
            mouse.mouseMove(window.contentItem, end.x, end.y, -1, Qt.LeftButton);
            mouse.mouseRelease(window.contentItem, end.x, end.y);
        }
        // Held near the right edge of the tracks, where they scroll by themselves.
        function dragEdge(document: string, title: string): void {
            const from = rowPoint(document, title, 0.5);
            const board = named(window.contentItem, "overview");
            mouse.mousePress(window.contentItem, from.x, from.y);
            mouse.mouseMove(window.contentItem, from.x + 20, from.y, -1, Qt.LeftButton);
            shell.held = Qt.point(board.mapToItem(window.contentItem, board.width - 12, 0).x, from.y);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
        }
        function moveHeld(dx: int, dy: int): void {
            shell.held = Qt.point(held.x + dx, held.y + dy);
            mouse.mouseMove(window.contentItem, held.x, held.y, -1, Qt.LeftButton);
        }
        function release(modifiers: int): void {
            mouse.mouseRelease(window.contentItem, held.x, held.y, Qt.LeftButton, modifiers);
        }
        function keyDown(code: int): void { mouse.keyPress(code); }
        function keyUp(code: int): void { mouse.keyRelease(code); }
        function foldRow(document: string, title: string): void {
            const tree = named(window.contentItem, "overview");
            const head = tree.rows.findIndex(row => row.column
                && [row.title, row.detail, window.documentPath(row.doc)].includes(document));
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
                label: tree.dragging ? tree.dragLabel : "",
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

        // The entries of the presentation selector of Overview, opened by the caller.
        function filterEntries(): var {
            const found = [];
            const visit = item => {
                if (item.objectName === "filterEntry" && item.visible)
                    found.push(item);
                for (const child of item.children)
                    visit(child);
            };
            visit(named(window.contentItem, "presentationFilter").popup.contentItem);
            return found.sort((a, b) => a.index - b.index);
        }
        function project(): string {
            openFilter();
            const result = JSON.stringify(filterEntries().map(item => [item.entry.label, item.current]));
            closeFilter();
            return result;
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

        function surfaceHierarchy(): string {
            const scene = window.contentItem;
            const left = named(named(scene, "tree").pane, "structureGround");
            const work = named(scene, "workSurface");
            const tools = named(scene, window.overview ? "overviewAssistantSurface" : "toolsSurface");
            const rule = named(scene, "workSplitter").children[0];
            const swatch = (item) => item.visible ? String(item.color) : "";
            const within = (item, surface) => {
                const start = item.mapToItem(surface, 0, 0);
                return start.x >= 0 && start.y >= 0 && start.x + item.width <= surface.width
                    && start.y + item.height <= surface.height;
            };
            const workspace = window.overview ? named(scene, "overview") : pane("EditorPane");
            return JSON.stringify({
                bar: swatch(named(scene, "mainBarSurface")),
                left: swatch(left),
                work: swatch(work),
                overview: swatch(named(named(scene, "overview"), "structureGround")) || swatch(work),
                tools: swatch(tools),
                separator: String(rule.color),
                thickness: rule.height,
                previewInWork: within(pane("PreviewPane"), work),
                workspaceInWork: within(workspace, work),
                toolsInSide: (window.overview ? [pane("Dock")] : [pane("ResourcePane"), pane("Dock")])
                    .every(item => within(item, tools))
            });
        }

        function qmdAppearance(): string {
            const editor = pane("EditorPane");
            const status = named(editor, "qmdSaveStatus");
            const source = editor.textField;
            const controls = named(window.contentItem, "slideControls");
            const number = named(controls, "slideNumber");
            const navigation = number.parent;
            const playback = control(controls, "Previous fragment").parent;
            return JSON.stringify({
                sourceTop: source.mapToItem(editor, 0, 0).y,
                gutterTop: named(editor, "qmdGutter").mapToItem(editor, 0, 0).y,
                foldMarginTop: named(editor, "structureMargin").mapToItem(editor, 0, 0).y,
                sourceBackground: String(named(editor, "qmdSurface").color),
                sourceFont: source.font.family,
                status: status.text,
                statusFont: status.font.family,
                headerPresent: !!named(editor, "slideName"),
                renderControls: !!control(controls, "Render again, without running code cells (F5)")
                    || !!control(controls, "Render with execution: run the code cells, this once (Ctrl+F5)"),
                expandPreview: !!control(pane("PreviewPane"), "maximizePreview"),
                controlsFit: navigation.x + navigation.width <= playback.x + 1
            });
        }

        function layoutState(): var {
            const frame = find(window.contentItem, "PreviewPane");
            const resources = find(window.contentItem, "ResourcePane");
            const editor = find(window.contentItem, "EditorPane");
            const overview = named(window.contentItem, "overview");
            const slide = named(frame, "slideFrame");
            const top = item => item.mapToItem(window.contentItem, 0, 0);
            return {editor: editor.visible ? editor.height : 0, resources: resources.visible ? resources.height : 0,
                previewWidth: frame.width, preview: frame.visible ? frame.height : 0,
                dockWidth: pane("Dock").visible ? pane("Dock").width : 0,
                dockHeight: pane("Dock").visible ? pane("Dock").height : 0,
                overviewAt: [top(overview).x, top(overview).y],
                overview: overview.visible ? overview.width : 0,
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

        function watchExtensionInvalidations(): void {
            shell.extensionInvalidations = [];
            extensionEvents.target = pane("Dock").backend;
        }

        function extensionInvalidations(): var { return shell.extensionInvalidations; }

        function assistantContextState(): var {
            const dock = pane("Dock");
            const panel = dock.panel(dock.assistant);
            const send = panel ? control(panel, "Send message") : null;
            return {mode: dock.mode, extensions: dock.extensionsAvailable, execution: dock.execution,
                scope: panel?.scope, activeScope: panel?.activeScope, scopes: panel?.scopes,
                history: panel?.snapshotTurns(), waiting: panel?.waiting,
                draft: panel?.draft, files: panel?.extensionFiles, file: panel?.extensionFile,
                proposal: !!panel?.proposal, sendRadius: send?.background?.radius};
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
        function diagnosticsState(): var {
            const scene = window.contentItem;
            const button = named(scene, "diagnosticsButton");
            const panel = button.panel;
            const dot = named(button, "diagnosticsIndicator");
            const buttonEnd = button.mapToItem(scene, button.width, button.height);
            const at = panel.visible ? panel.contentItem.mapToItem(scene, -panel.leftPadding, -panel.topPadding)
                : Qt.point(0, 0);
            const tabs = ["Render log", "Errors", "Clear the errors"].map(label => control(panel.contentItem, label))
                .filter(tab => tab).map(tab => tab.mapToItem(scene, tab.width, 0).x);
            return {visible: panel.visible, kind: window.diagnosticsKind, x: at.x, y: at.y,
                width: panel.width, height: panel.height, edges: tabs, dot: dot.visible ? String(dot.color) : "",
                right: buttonEnd.x, top: buttonEnd.y, windowSize: [scene.width, scene.height],
                log: [panel.logErrors, panel.logWarnings], errors: [panel.errors, panel.warnings]};
        }

        function diagnosticsScroll(wheel: bool): string {
            const panel = named(window.contentItem, "diagnosticsButton").panel;
            const view = panel.app.diagnosticsKind === "log"
                ? named(panel.contentItem, "renderLog").contentItem : named(panel.contentItem, "errorList");
            if (wheel)
                mouse.mouseWheel(view, view.width / 2, 30, 0, -240);
            return JSON.stringify([view.contentY, view.height, view.contentHeight]);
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
        function maximizePane(name: string): void { window.maximizePane(name); }
        // Marks the panes and sessions, then tells which of them are still the same objects.
        function mark(): void {
            shell.marked = ["StructurePane", "EditorPane", "PreviewPane", "ResourcePane", "Dock"].map(pane)
                .concat([named(window.contentItem, "overview"), pane("Dock").panel(pane("Dock").assistant),
                    pane("Dock").terminals?.selected ?? window, named(window.contentItem, "diagnosticsButton").panel]);
        }
        function same(): bool {
            const now = ["StructurePane", "EditorPane", "PreviewPane", "ResourcePane", "Dock"].map(pane)
                .concat([named(window.contentItem, "overview"), pane("Dock").panel(pane("Dock").assistant),
                    pane("Dock").terminals?.selected ?? window, named(window.contentItem, "diagnosticsButton").panel]);
            return now.length === shell.marked.length && now.every((item, at) => item === shell.marked[at]);
        }
        function shellText(text: string): void { pane("Dock").terminals.selected.terminal.session.sendText(text); }

        function grab(path: string): void {
            window.contentItem.children.find(item => item.objectName === "surface").grabToImage(result => result.saveToFile(path));
        }
    }
}
