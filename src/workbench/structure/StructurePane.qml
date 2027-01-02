pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic
import "../Wheel.js" as Wheel

// Lectures, sections, blocks and slides: in Edit mode one tree of the active presentation, with
// thumbnails; in Overview the presentations shown, as the tracks of a Timeline or in the columns of
// a ContactSheet. The model, the selection, the drag and the operations are the same in all.
Item {
    id: root

    required property var backend
    required property var app
    property var rows: []
    property int thumbWidth: overview ? 0 : 128      // of the tree; the Overview sizes its own
    // The mode of the Overview; the tree of Edit mode has none.
    readonly property string mode: overview ? app.overviewMode : ""
    readonly property bool sheeted: mode === "sheet"
    readonly property bool timelined: mode === "timeline"
    // What tells the blocks of a presentation apart.
    readonly property var tints: [Shared.Config.accent, Shared.Config.stateGood, Shared.Config.stateWarning,
        Shared.Config.image, Shared.Config.code]
    // Presentation -> the shape of its slides, learnt from their pictures.
    property var ratios: ({})
    readonly property int indent: 18
    readonly property color guide: Shared.Config.splitter

    // Drag state: the rows being moved and where they would land.
    property var dragIds: []
    property string dragDoc: ""
    property int dropIndex: -1
    property int hoverIndex: -1
    property string dropWhere: ""
    property string dropTarget: ""
    property point pointer: Qt.point(0, 0)      // in the pane
    readonly property bool dragging: dragIds.length > 0
    property bool dragCopy: false
    property var dropProblem: null              // "" when the drop may happen, else why not
    property string dropDoc: ""                 // the other presentation aimed at, "" for the same
    property int lineIndex: -1                  // the row the insertion line is drawn on
    property int lineDepth: 0
    property bool lineBelow: false
    signal dragCancelled()
    // What the selected sections and blocks carry along, and the rows a paste would move.
    readonly property var covered: Logic.covered(backend.trees[app.doc]?.tree, app.selection)
    readonly property var selectionCoverage: Logic.covered(backend.trees[app.doc]?.tree, app.selection, "block")

    property bool overview: false
    // In Overview, where each presentation starts among the rows and how many follow its header.
    readonly property var columns: {
        const result = [];
        rows.forEach((row, index) => {
            if (row.column)
                result.push({head: index, count: 0});
            else if (result.length)
                result[result.length - 1].count++;
        });
        return result;
    }
    readonly property int minimumColumnWidth: 280
    readonly property int columnWidth: Math.max(minimumColumnWidth, Math.floor(width / Math.max(1, columns.length)))
    readonly property alias board: board

    // What the tree showed last, and how far each presentation was scrolled in it.
    property string shownDoc: ""
    property var scrolls: ({})
    // New path -> old, of the presentations renamed since the rows were built.
    property var moves: ({})
    // The selection when the pane was last hidden: unchanged, its scroll is left as it is.
    property string seen: ""

    // The branches the header button folds or unfolds together; documents keep their own state.
    property var branches: []
    readonly property bool folded: sheeted
        ? blockKeys.length > 0 && blockKeys.every(key => app.closedGroups[key] === true)
        : branches.length > 0 && branches.every(key => app.expanded[key] === false)
    // The blocks of the contact sheet, those inside a closed one included.
    property var blockKeys: []

    // The row whose name is being typed: {doc, id}, or null.
    property var renaming: null
    readonly property int renamingIndex: renaming
        ? rows.findIndex(row => row.doc === renaming.doc && row.id === renaming.id) : -1
    signal nameRequested()

    function renamable(row) {
        return !!row && ["slide", "section", "block"].includes(row.kind);
    }

    function shaped(path, ratio) {
        if (Math.abs((ratios[path] ?? 16 / 9) - ratio) > 0.01)
            ratios = Object.assign({}, ratios, {[path]: ratio});
    }

    // Whether the active presentation is left out of Overview: nothing acts on what is not there.
    function unseen() {
        return overview && app.doc !== "" && app.excluded.includes(app.doc);
    }

    function editName() {
        if (app.selection.length > 1)
            return;
        const index = rows.findIndex(row => row.doc === app.doc && row.id === app.primary && row.kind !== "part");
        const row = rows[index];
        if (!renamable(row))
            return;
        // A thumbnail has no title to type in.
        if (overview) {
            const subject = app.nameSubject(row.doc, row.id);
            app.askName("Name", subject.value, value => app.renameNode(subject, value));
            return;
        }
        showRow(index);
        renaming = {doc: row.doc, id: row.id};
        nameRequested();
    }

    Rectangle {
        z: -1
        objectName: "structureGround"
        anchors.fill: parent
        visible: !root.overview || root.timelined
        color: root.timelined ? Shared.Config.surfaceTimeline : Shared.Config.surfacePanel
    }

    // --- Views ----------------------------------------------------------------------------------

    function views() {
        if (!overview)
            return [single];
        if (timelined)
            return timeline.item ? [timeline.item] : [];
        const result = [];
        for (let i = 0; i < repeater.count; ++i) {
            const view = repeater.itemAt(i).tree;
            if (view)
                result.push(view);
        }
        return result;
    }

    function viewOf(index) {
        return views().find(view => index === view.head
            || index >= view.first && index < view.first + view.count) ?? null;
    }

    // Scroll the row into view, and its column.
    function showRow(index) {
        const view = viewOf(index);
        if (!view)
            return;
        view.show(index);
        if (sheeted) {
            const column = view.parent.parent;
            board.contentX = Math.max(0, Math.min(column.x,
                Math.max(board.contentX, column.x + column.width - board.width)));
        }
    }

    // A sideways wheel, or Shift and the wheel, moves across the columns.
    function scrollColumns(wheel) {
        const input = Wheel.input(wheel);
        const scroll = Wheel.distance(input, 1);
        const shifted = input.modifiers & Qt.ShiftModifier;
        const delta = scroll.x || (shifted ? scroll.y : 0);
        if (!sheeted || !delta)
            return false;
        board.contentX = Math.max(0, Math.min(board.contentWidth - board.width, board.contentX - delta));
        return true;
    }

    function renamed(map) {
        const next = Object.assign({}, moves);
        for (const old in map) {
            next[map[old]] = next[old] ?? old;
            if (scrolls[old] !== undefined)
                scrolls[map[old]] = scrolls[old];
            if (shownDoc === old)
                shownDoc = map[old];
            if (renaming?.doc === old)
                renaming = null;
        }
        moves = next;
    }

    function rebuild() {
        const course = backend.course;
        const trees = backend.trees;
        if (overview) {
            const before = {};
            for (const view of views())
                before[view.headRow?.doc ?? ""] = view.position();
            // The column at the left edge stays there, whatever comes or goes before it.
            const left = columns.length ? Math.min(columns.length - 1, Math.floor(board.contentX / columnWidth)) : -1;
            const anchor = left < 0 ? "" : rows[columns[left].head]?.doc ?? "";
            const offset = board.contentX - Math.max(0, left) * columnWidth;
            const contentX = board.contentX;
            // From the mode itself: `sheeted` may not have followed it yet.
            const sheet = mode === "sheet";
            rows = Logic.sheet(course, app.displayed, trees, sheet ? app.closedGroups : {});
            blockKeys = sheet ? Logic.sheet(course, app.displayed, trees, {}).filter(row => row.group)
                .map(row => row.key) : [];
            branches = [];
            for (const view of views()) {
                const path = view.headRow?.doc ?? "";
                view.restore(before[moves[path] ?? path]);
            }
            if (sheet) {
                const now = columns.findIndex(column => {
                    const path = rows[column.head].doc;
                    return (moves[path] ?? path) === anchor;
                });
                board.contentX = Math.max(0, Math.min(now < 0 ? contentX : now * columnWidth + offset,
                    board.contentWidth - board.width));
            }
            moves = {};
            app.prioritize();
            return;
        }
        scrolls[shownDoc] = single.position();
        shownDoc = app.doc;
        const documents = app.presentations.filter(item => item.path === shownDoc);
        const open = Object.assign({}, app.expanded, {[shownDoc]: true});
        // The course and document rows are supplied by the top bar in Editor.
        const items = Logic.flatten(course, documents, trees, open).slice(2);
        for (const row of items) {
            row.depth -= 2;
            row.guides = row.guides.slice(1);
        }
        rows = items;
        branches = Logic.branches(course, documents, trees);
        single.restore(scrolls[shownDoc] ?? 0);
        app.prioritize();
    }

    // Another mode: other rows, from the top, the selection brought back into view.
    // Once everything that depends on the mode has followed it.
    onModeChanged: Qt.callLater(showMode)
    function showMode() {
        if (!overview || !visible)
            return;
        renaming = null;
        cancelDrag();
        rebuild();
        for (const view of views())
            view.restore(null);
        reveal();
    }

    // The row the cursor is on: the shown part when its slide is unfolded, else the node itself.
    function indexOfSelection() {
        const cursor = app.selection.includes(app.lead) ? app.lead : app.primary;
        let whole = rows.findIndex(row => row.doc === app.doc && stands(row, cursor));
        // The opening slide under a folded Cover is that row.
        if (whole < 0)
            whole = rows.findIndex(row => row.doc === app.doc && row.kind === "cover" && row.target === cursor);
        // Not shown in this mode: what holds it, else its presentation.
        if (whole < 0 && overview && cursor) {
            const data = backend.trees[app.doc];
            const around = data ? Logic.ancestors(data.tree, cursor).reverse() : [];
            for (let i = 0; whole < 0 && i < around.length; ++i)
                whole = rows.findIndex(row => row.doc === app.doc && row.id === around[i]);
            if (whole < 0)
                whole = rows.findIndex(row => row.column && row.doc === app.doc);
        }
        const shown = whole < 0 || app.currentPart < 0 ? -1
            : rows.findIndex((row, at) => at > whole && row.doc === app.doc && row.id === cursor
                && row.part === app.currentPart);
        return shown < 0 ? whole : shown;
    }

    // Whether something selected is inside a closed row: no key or menu acts on what is not seen.
    function hiddenSelection() {
        const data = backend.trees[app.doc];
        if (!overview || !data)
            return false;
        const shown = id => rows.some(row => row.doc === app.doc && stands(row, id));
        return app.selection.includes("title") && !shown("title")
            || Logic.outermost(data.tree, app.selection).some(node => !shown(node.id));
    }

    // Whether a row is how a node shows. In Overview a section is also its title slide, which the
    // slide preview goes through on its own.
    function stands(row, id) {
        return row.id === id || overview && row.kind === "section" && row.slide?.id === id;
    }

    function isSelected(row) {
        if (!row || row.doc !== app.doc || !app.selection.some(id => stands(row, id)))
            return false;
        const single = app.selection.length === 1 && app.currentPart >= 0;
        if (row.kind === "part")
            return single && row.part === app.currentPart;
        return !(single && row.kind === "slide" && row.expandable && row.open);
    }

    function reveal() {
        Qt.callLater(() => {
            const index = root.indexOfSelection();
            if (index >= 0)
                root.showRow(index);
        });
    }

    // The slides whose thumbnails are on screen or about to be, by presentation.
    function previewed() {
        const result = {};
        if (!visible || !overview && thumbWidth <= 0)
            return result;
        const add = i => {
            const row = rows[i];
            if (row?.slide && row.kind !== "document")
                (result[row.doc] || (result[row.doc] = new Set())).add(row.slide.hash);
        };
        for (const view of views()) {
            if (view.visibleRows) {
                (view.thumbnailRows ? view.thumbnailRows() : view.visibleRows()).forEach(add);
                continue;
            }
            const range = view.onScreen ? view.visibleRange() : null;
            if (!range)
                continue;
            for (let i = Math.max(view.first, range.first - 2); i <= Math.min(view.first + view.count - 1, range.last + 6); ++i)
                add(i);
        }
        for (const path in result)
            result[path] = [...result[path]];
        return result;
    }

    function focusTree() {
        (viewOf(indexOfSelection()) ?? views()[0])?.view.forceActiveFocus();
    }

    function moveCursor(step, extend) {
        let index = indexOfSelection() + step;
        // A range stays among the slides, sections and blocks.
        const skipped = ["cover", "document"];
        while (index >= 0 && index < rows.length && skipped.includes(rows[index].kind))
            index += step;
        if (index < 0 || index >= rows.length)
            return;
        app.select(rows[index], extend ? "range" : "single", rows);
        showRow(index);
    }

    // ↑ and ↓ among thumbnails: a line at a time, or a track.
    function moveLine(direction, extend) {
        const at = indexOfSelection();
        const index = viewOf(at)?.neighbour(at, direction) ?? -1;
        if (index < 0)
            return moveCursor(direction, extend);
        app.select(rows[index], extend ? "range" : "single", rows);
        showRow(index);
    }

    function handleKey(event) {
        const control = event.modifiers & Qt.ControlModifier;
        const alt = event.modifiers & Qt.AltModifier;
        const shift = event.modifiers & Qt.ShiftModifier;
        const row = root.rows[root.indexOfSelection()];
        event.accepted = true;
        const acts = control && [Qt.Key_C, Qt.Key_X, Qt.Key_V, Qt.Key_D, Qt.Key_G].includes(event.key)
            || alt && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)
            || event.key === Qt.Key_Delete || event.key === Qt.Key_F2;
        if (unseen() && (acts || control && (event.key === Qt.Key_A || event.key === Qt.Key_N))) {
            root.app.notify("The active presentation is not shown in Overview.");
            return;
        }
        if (acts && !dragging && hiddenSelection()) {
            root.app.openSelection();
            root.app.notify("The selection is now shown: press again.");
            return;
        }
        if (dragging) {
            if (event.key === Qt.Key_Escape)
                root.cancelDrag();
            else if (event.key === Qt.Key_Control)
                root.setCopy(true);
        } else if (event.key === Qt.Key_Escape)
            root.app.dismiss();
        else if (control && event.key === Qt.Key_C)
            root.app.copy(false);
        else if (control && event.key === Qt.Key_X)
            root.app.copy(true);
        else if (control && event.key === Qt.Key_V)
            root.app.paste(false);
        else if (control && event.key === Qt.Key_A)
            root.app.selectAll();
        else if (alt && (event.key === Qt.Key_Up || event.key === Qt.Key_Down))
            root.app.shift(event.key === Qt.Key_Up ? -1 : 1);
        else if (sheeted && !shift && row?.group && row.open === (event.key === Qt.Key_Left)
                && (event.key === Qt.Key_Left || event.key === Qt.Key_Right))
            root.app.toggle(row);
        else if (overview && (event.key === Qt.Key_Left || event.key === Qt.Key_Right))
            root.moveCursor(event.key === Qt.Key_Left ? -1 : 1, shift);
        else if (overview && (event.key === Qt.Key_Up || event.key === Qt.Key_Down))
            root.moveLine(event.key === Qt.Key_Up ? -1 : 1, shift);
        else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down)
            root.moveCursor(event.key === Qt.Key_Up ? -1 : 1, shift);
        else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && row) {
            if (row.expandable && row.open === (event.key === Qt.Key_Left))
                root.app.toggle(row);
            else if (!row.expandable && row.slide)
                root.app.browse(event.key === Qt.Key_Left ? -1 : 1);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            root.app.focusEditor();
        else if (event.key === Qt.Key_Delete)
            root.app.operate("delete", {});
        else if (control && event.key === Qt.Key_D)
            root.app.operate("duplicate", {});
        else if (control && event.key === Qt.Key_N)
            root.app.newSlide();
        else if (control && event.key === Qt.Key_G)
            root.app.group();
        else if (event.key === Qt.Key_F2)
            root.editName();
        else
            event.accepted = false;
    }

    function editEntirePresentation() {
        app.setSelection(app.doc, ["doc"], "doc");
    }

    // The entries that make sense for what is selected.
    function menuEntries() {
        const data = backend.trees[app.doc];
        const nodes = data ? Logic.outermost(data.tree, app.selection) : [];
        const one = app.selection.length === 1 && nodes.length === 1 ? nodes[0] : null;
        const many = nodes.length > 0;
        const held = app.clipboard !== null;
        const groups = [
            [
                {text: "New slide here", glyph: "󰐕", shortcut: "Ctrl+N", run: () => app.newSlide()},
                !overview && {text: "Edit entire presentation", run: () => editEntirePresentation()}
            ], [
                many && {text: "Cut", glyph: "󰆐", shortcut: "Ctrl+X", run: () => app.copy(true)},
                many && {text: "Copy", glyph: "󰆏", shortcut: "Ctrl+C", run: () => app.copy(false)},
                held && {text: many ? "Paste" : "Paste at the end", glyph: "󰆒", shortcut: "Ctrl+V",
                    run: () => app.paste(false)},
                held && ["block", "section"].includes(one?.kind)
                    && {text: "Paste inside", glyph: "󰆒", run: () => app.paste(true)},
                many && {text: "Duplicate", glyph: "󰆑", shortcut: "Ctrl+D", run: () => app.operate("duplicate", {})}
            ], many ? [
                {text: timelined ? "Move left" : "Move up", glyph: timelined ? "󰁍" : "󰁝",
                    shortcut: "Alt+↑", run: () => app.shift(-1)},
                {text: timelined ? "Move right" : "Move down", glyph: timelined ? "󰁔" : "󰁅",
                    shortcut: "Alt+↓", run: () => app.shift(1)}
            ] : [], many ? [
                {text: "Group into a block", glyph: "󰉗", shortcut: "Ctrl+G", run: () => app.group()},
                renamable(one) && {text: "Rename", glyph: "󰑕", shortcut: "F2", run: () => root.editName()},
                root.timelined && one?.kind === "block"
                    && {text: "Edit planned duration…", glyph: "󰔛",
                        run: () => app.editDuration(app.doc, one.id)},
                one?.kind === "block" && (one.duration != null || one.durationProblem)
                    && {text: "Reset duration", run: () => app.operate("duration",
                        {target: one.id, value: "", rev: data.rev})},
                one?.kind === "block"
                    && {text: "Edit description…", glyph: "󰦨", run: () => app.describeBlock(app.doc, one.id)},
                one?.kind === "block"
                    && {text: "Remove block markers", glyph: "󰉖", run: () => app.ungroup()},
                {text: (app.selectionCommented ? "Show " : "Hide ") + (one?.kind === "section" ? "section" : "slide"),
                    glyph: app.selectionCommented ? "󰈈" : "󰈉", run: () => app.toggleHidden()}
            ] : [], many ? [
                {text: "Delete", glyph: "󰩹", shortcut: "Del", danger: true, run: () => app.operate("delete", {})}
            ] : []
        ];
        const entries = [];
        for (const group of groups) {
            const shown = group.filter(entry => entry);
            if (shown.length)
                entries.push(...(entries.length ? [{separator: true}] : []), ...shown);
        }
        return entries;
    }

    function openMenu(anchor, x, y) {
        if (unseen())
            return;
        if (hiddenSelection())
            app.openSelection();
        menu.entries = menuEntries();
        menu.openAt(anchor, x, y);
    }

    // --- Drag and drop --------------------------------------------------------------------------

    property var draggedRows: new Set()
    readonly property Item dragVisual: preview.visual
    readonly property string dragLabel: preview.label

    function dragVeil(row, covered) {
        return !preview.pending && dragging && row?.doc === dragDoc
            && (draggedRows.has(row.id) || (overview && row.kind === "section"
                && draggedRows.has(row.slide?.id)) || covered);
    }

    function startDrag(row, item) {
        dragDoc = row.doc;
        dragIds = app.selection.filter(id => id !== "doc" && id !== "title");
        draggedRows = new Set(dragIds);
        preview.capture(item);
    }

    function dragTo(point, copy) {
        pointer = point;
        dragCopy = copy;
        updateDrop();
    }

    function setCopy(copy) {
        if (copy === dragCopy)
            return;
        dragCopy = copy;
        updateDrop();
    }

    function cancelDrag() {
        dragIds = [];
        draggedRows = new Set();
        preview.clear();
        dropIndex = -1;
        lineIndex = -1;
        dropProblem = null;
        dragCancelled();
    }

    // The view under the pointer. The tree and the timeline take it wherever it is sideways.
    function viewUnderPointer() {
        return views().find(view => {
            const at = root.mapToItem(view, pointer.x, pointer.y);
            return !sheeted || at.x >= 0 && at.x < view.width;
        }) ?? null;
    }

    // The last row under this one: what follows deeper than it, in its presentation.
    function lastUnder(index) {
        const row = rows[index];
        while (rows[index + 1] && rows[index + 1].doc === row.doc && rows[index + 1].depth > row.depth)
            index++;
        return index;
    }

    // Where the drop would go: the row aimed at, how, whether it may, and where the line is drawn.
    function updateDrop() {
        dropIndex = -1;
        lineIndex = -1;
        dropProblem = null;
        dropDoc = "";
        const view = viewUnderPointer();
        if (!view)
            return;
        const local = root.mapToItem(view, pointer.x, pointer.y);
        const aimed = view.aim(local.x, local.y, dragDoc);
        if (!aimed)
            return;
        let index = aimed.index;
        const ratio = aimed.ratio;
        // A part is its slide, and a drop on it goes after the whole.
        const part = !aimed.documentEnd && rows[index]?.kind === "part";
        while (!aimed.documentEnd && rows[index]?.kind === "part")
            index--;
        const row = rows[index];
        if (!row || !aimed.documentEnd && ["cover", "title"].includes(row.kind))
            return;
        const document = aimed.documentEnd || row.kind === "document";
        const data = backend.trees[row.doc];
        const source = backend.trees[dragDoc];
        if (!data || !source)
            return;
        const same = row.doc === dragDoc;
        const dragged = Logic.outermost(source.tree, dragIds);
        if (!dragged.length)
            return;
        let aim = row.id;
        let node = document ? data.tree : row.node;
        let where;
        // Among thumbnails a section is its title slide: a drop goes before the section, or after
        // that slide.
        if (document)
            where = "inside";
        else if (overview && row.kind === "section") {
            where = ratio < 0.5 ? "before" : "after";
            if (where === "after") {
                node = node.children[0];
                aim = node.id;
            }
        } else if (row.kind === "slide")
            where = !part && ratio < 0.5 ? "before" : "after";
        else if (row.kind === "block")
            where = ratio < 0.3 ? "before" : ratio > 0.75 ? "after" : "inside";
        else {
            // A section inside one of its level or deeper would only follow it; a block never is in one.
            const nests = dragged.every(item => item.kind === "slide"
                || item.kind === "section" && item.level > node.level);
            where = ratio < 0.35 ? "before" : nests ? "inside" : "after";
        }
        const position = Logic.insertLine(data.tree, node, where);
        let problem = Logic.dropProblem(data.tree, dragged, same, position, dragCopy);
        // Onto what is being moved: a single branch stays where it is, anything else would go into itself.
        if (same && !dragCopy && !document && dragged.some(item => Logic.find(item, row.id)))
            problem = dragged.length === 1 && dragged[0].id === row.id && where !== "inside" ? null
                : "A branch cannot go into itself";
        if (problem === null)
            return;
        dropIndex = index;
        dropTarget = document ? "doc" : aim;
        dropDoc = same ? "" : row.doc;
        dropWhere = where;
        dropProblem = problem;
        if (document) {
            // The line is under the last row of the presentation.
            let last = index;
            while (rows[last + 1]?.doc === row.doc)
                last++;
            lineIndex = last;
            lineDepth = aimed.documentEnd ? 0 : row.depth + 1;
            lineBelow = true;
        } else {
            // A thumbnail takes the line on its side; a block, after it, under its last slide.
            lineIndex = where === "before" || overview && !row.group ? index : lastUnder(index);
            lineDepth = where === "inside" ? row.depth + 1 : row.depth;
            lineBelow = where !== "before";
        }
    }

    function drop(copy) {
        setCopy(copy);
        const row = dropIndex >= 0 ? rows[dropIndex] : null;
        const ids = dragIds;
        const source = dragDoc;
        const where = dropWhere;
        const problem = dropProblem;
        const target = dropTarget;
        cancelDrag();
        if (!row)
            return;
        if (problem) {
            app.notify(problem + ".", true);
            return;
        }
        app.operate(copy ? "copy" : "move", {doc: source, ids,
            dstDoc: row.doc === source ? "" : row.doc,
            target,
            where: target === "doc" ? "after" : where});
    }

    // Ids are positions: a presentation read again during a drag may have renumbered what is held.
    Connections {
        target: root.backend
        function onTreeUpdated(path) {
            if (root.dragging && (path === root.dragDoc || path === root.rows[root.dropIndex]?.doc))
                root.cancelDrag();
        }
    }

    // The Overview is only kept up to date while it is shown.
    onVisibleChanged: {
        renaming = null;
        const selected = JSON.stringify([app.doc, app.primary, app.currentPart]);
        if (!visible) {
            seen = selected;
            return;
        }
        rebuild();
        if (selected !== seen)
            reveal();
    }
    onThumbWidthChanged: Qt.callLater(rebuild)

    Timer {
        interval: 30
        repeat: true
        running: root.dragging
        onTriggered: {
            let moved = false;
            if (root.sheeted) {
                const x = root.pointer.x;
                const sideways = x < 40 ? -14 : x > board.width - 40 ? 14 : 0;
                const before = board.contentX;
                board.contentX = Math.max(0, Math.min(board.contentWidth - board.width, before + sideways));
                moved = board.contentX !== before;
            }
            const view = root.viewUnderPointer();
            if (view) {
                const at = root.mapToItem(view, root.pointer.x, root.pointer.y);
                moved = view.edgeScroll(at.x, at.y) || moved;
            }
            if (moved)
                root.updateDrop();
        }
    }

    // Hovering a closed lecture while dragging opens it.
    Timer {
        interval: 700
        running: root.dragging && root.dropIndex >= 0
        onTriggered: {
            const row = root.rows[root.dropIndex];
            if (row && row.kind !== "slide" && row.expandable && !row.open && !root.dropProblem)
                root.app.toggle(row);
        }
    }

    Item {
        id: header
        width: parent.width
        height: Shared.Config.tabHeight + Shared.Config.compactSpacing
        ViewControl {
            id: modeControl
            visible: root.overview
            anchors.left: parent.left
            anchors.leftMargin: Shared.Config.compactSpacing
            anchors.verticalCenter: parent.verticalCenter
            mode: root.mode
            onModeChosen: mode => root.app.setMode(mode)
        }
        Rectangle {
            visible: root.overview
            anchors.left: modeControl.right
            anchors.leftMargin: Shared.Config.compactSpacing
            anchors.verticalCenter: parent.verticalCenter
            width: 1
            height: Shared.Config.controlHeight - 8
            color: Shared.Config.splitter
        }
        Loader {
            id: overviewFilter
            active: root.overview
            visible: active
            anchors.left: modeControl.right
            anchors.leftMargin: Shared.Config.controlSpacing + Shared.Config.compactSpacing
            anchors.verticalCenter: parent.verticalCenter
            sourceComponent: PresentationFilter {
                objectName: "presentationFilter"
                backend: root.backend
                app: root.app
            }
        }
        Shared.PanelHeader {
            objectName: "structureHeader"
            anchors.left: root.overview ? overviewFilter.right : parent.left
            anchors.right: parent.right
            anchors.margins: Shared.Config.compactSpacing
            anchors.leftMargin: root.overview ? Shared.Config.controlSpacing : 0
            // On the line of the other headers, under the same margin.
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 0
            height: Shared.Config.tabHeight
            title: root.timelined ? "" : root.overview ? "Overview" : "Structure"
            glyph: ""
            actions: [
                Row {
                    id: zoomControls
                    visible: root.timelined
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Shared.Config.compactSpacing

                    function zoomTo(unit) {
                        timeline.item?.deferZoom();
                        timeline.item?.zoomTo(unit);
                    }

                    Shared.PopupActionButton {
                        objectName: "timelineZoomOut"
                        compact: true
                        quiet: true
                        text: "−"
                        tooltip: "Zoom out"
                        enabled: zoomSlider.value > zoomSlider.from
                        onClicked: zoomControls.zoomTo(timeline.item.unit / 1.2)
                    }
                    Shared.ThinSlider {
                        id: zoomSlider
                        objectName: "timelineZoom"
                        width: 84
                        accent: Shared.Config.accent
                        handleShown: true
                        from: Math.log(timeline.item?.minimumUnit ?? 3)
                        to: Math.log(timeline.item?.maximumUnit ?? 240)
                        stepSize: 0
                        value: Math.log(timeline.item?.unit ?? 3)
                        Accessible.name: "Horizontal zoom"
                        onMoved: zoomControls.zoomTo(Math.exp(value))
                    }
                    Shared.PopupActionButton {
                        objectName: "timelineZoomIn"
                        compact: true
                        quiet: true
                        text: "+"
                        tooltip: "Zoom in"
                        enabled: zoomSlider.value < zoomSlider.to
                        onClicked: zoomControls.zoomTo(timeline.item.unit * 1.2)
                    }
                    Rectangle {
                        width: 1
                        height: Shared.Config.controlHeight - 8
                        anchors.verticalCenter: parent.verticalCenter
                        color: Shared.Config.splitter
                    }
                    Shared.PopupActionButton {
                        objectName: "timelineFit"
                        compact: true
                        quiet: true
                        glyph: "󰡏"
                        tooltip: "Fit planned timeline"
                        onClicked: timeline.item?.fit()
                    }
                },
                Shared.PopupActionButton {
                    objectName: "editEntirePresentation"
                    compact: true
                    quiet: true
                    glyph: "󰈙"
                    tooltip: "Edit entire presentation"
                    visible: !root.overview
                    enabled: !!root.backend.trees[root.app.doc]
                    onClicked: root.editEntirePresentation()
                },
                Shared.PopupActionButton {
                    objectName: "foldAll"
                    compact: true
                    quiet: true
                    glyph: root.folded ? "\ueb95" : "\ueac5"
                    tooltip: root.folded ? "Unfold all" : "Fold all"
                    visible: !root.timelined
                    enabled: root.sheeted ? root.blockKeys.length > 0 : root.branches.length > 0
                    onClicked: root.sheeted ? root.app.closeGroups(root.blockKeys, !root.folded)
                        : root.app.foldAll(root.branches, !root.folded)
                }
            ]
        }
    }

    StructureTree {
        id: single
        objectName: "tree"
        anchors.fill: parent
        anchors.topMargin: header.height
        visible: !root.overview
        pane: root
        // Empty in Overview: hidden, its name field would still take the keyboard.
        count: root.overview ? 0 : root.rows.length
        thumbWidth: root.thumbWidth
    }

    Loader {
        id: timeline
        anchors.fill: parent
        anchors.topMargin: header.height
        active: root.timelined
        visible: active
        sourceComponent: Timeline {
            objectName: "timeline"
            pane: root
        }
    }

    // Under the columns, for what their rows leave: the strip of a scroll bar, a separator.
    MouseArea {
        anchors.fill: board
        visible: board.visible
        acceptedButtons: Qt.NoButton
        onWheel: wheel => wheel.accepted = root.scrollColumns(wheel)
    }

    Flickable {
        id: board
        anchors.fill: parent
        anchors.topMargin: header.height
        visible: root.sheeted
        clip: true
        contentWidth: root.columns.length * root.columnWidth
        contentHeight: height
        onContentXChanged: root.app.prioritize()
        onWidthChanged: root.app.prioritize()
        boundsBehavior: Flickable.StopAtBounds
        interactive: false
        ScrollBar.horizontal: ScrollBar {
            id: sideways
            policy: board.contentWidth > board.width ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        }

        Row {
            height: parent.height

            Repeater {
                id: repeater
                // A count, so that the columns and their scroll outlive a rebuild of the rows.
                model: root.sheeted ? root.columns.length : 0
                delegate: Item {
                    id: column
                    required property int index
                    readonly property var span: root.columns[index] ?? ({head: -1, count: 0})
                    readonly property var tree: shown.item
                    width: root.columnWidth
                    height: parent?.height ?? 0

                    Loader {
                        id: shown
                        anchors.fill: parent
                        anchors.rightMargin: Shared.Config.borderWidth
                        anchors.bottomMargin: sideways.policy === ScrollBar.AlwaysOn ? sideways.height : 0
                        sourceComponent: ContactSheet {
                            objectName: "sheet"
                            pane: root
                            head: column.span.head
                            first: column.span.head + 1
                            count: column.span.count
                            onScreen: column.x + column.width > board.contentX
                                && column.x < board.contentX + board.width
                        }
                    }
                    Shared.Separator {
                        visible: column.index < repeater.count - 1
                        anchors.right: parent.right
                        width: Shared.Config.borderWidth
                        height: parent.height
                    }
                }
            }
        }
    }

    Shared.Caption {
        objectName: "nothingShown"
        visible: root.overview && root.app.presentations.length > 0 && root.app.displayed.length === 0
        anchors.centerIn: parent
        text: "No presentation shown: choose some under Presentations"
        color: Shared.Config.textMuted
    }

    DragPreview {
        id: preview
        pane: root
    }

    Shared.ActionMenu {
        id: menu
        parent: root
        implicitWidth: 240
    }
}
