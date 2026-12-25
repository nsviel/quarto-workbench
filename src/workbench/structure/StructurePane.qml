pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// Lectures, sections, blocks and slides: in Edit mode one tree of the active presentation, with
// thumbnails; in Overview the presentations shown, one column each, in one of three modes: a
// StructureTree for Structure and Blocks, a ContactSheet for Thumbnails.
Item {
    id: root

    required property var backend
    required property var app
    property var rows: []
    property int thumbWidth: !columnar ? 128 : mode === "structure" ? 96 : 0
    // The mode of the Overview; the tree of Edit mode has none.
    readonly property string mode: columnar ? app.overviewMode : ""
    readonly property bool planning: mode === "blocks"
    readonly property bool sheeted: mode === "thumbnails"
    // What tells the blocks of a presentation apart.
    readonly property var tints: [Shared.Config.accent, Shared.Config.stateGood, Shared.Config.stateWarning,
        Shared.Config.image, Shared.Config.code]
    // Presentation -> the shape of its slides, learnt from their pictures.
    property var ratios: ({})
    readonly property int indent: 18
    // The Structure views, in Editor and Overview: their own ground, on which the lines need more.
    readonly property bool structural: !planning && !sheeted
    readonly property color guide: structural ? Shared.Config.splitter : Shared.Config.border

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

    property bool columnar: false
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
    readonly property bool folded: planning ? !rows.some(row => row.local && row.open)
        : branches.length > 0 && branches.every(key => app.expanded[key] === false)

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
        return columnar && app.doc !== "" && app.excluded.includes(app.doc);
    }

    function editName() {
        if (app.selection.length > 1)
            return;
        const index = rows.findIndex(row => row.doc === app.doc && row.id === app.primary && row.kind !== "part");
        const row = rows[index];
        if (!renamable(row))
            return;
        // A thumbnail has no title to type in.
        if (sheeted) {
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
        color: root.structural ? Shared.Config.surfaceStructure : Shared.Config.surfacePanel
    }

    // --- Views ----------------------------------------------------------------------------------

    function views() {
        if (!columnar)
            return [single];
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
        if (columnar) {
            const column = view.parent.parent;
            board.contentX = Math.max(0, Math.min(column.x,
                Math.max(board.contentX, column.x + column.width - board.width)));
        }
    }

    // A sideways wheel, or Shift and the wheel, moves across the columns.
    function scrollColumns(wheel) {
        const shifted = wheel.modifiers & Qt.ShiftModifier;
        const delta = wheel.angleDelta.x || (shifted ? wheel.angleDelta.y : 0);
        if (!columnar || !delta)
            return false;
        board.contentX = Math.max(0, Math.min(board.contentWidth - board.width, board.contentX - delta));
        return true;
    }

    // The header of the column of a presentation, scrolled into view.
    function showColumn(path) {
        const view = views().find(item => item.headRow?.doc === path);
        if (view)
            showRow(view.head);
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
        if (columnar) {
            const before = {};
            for (const view of views())
                before[view.headRow?.doc] = view.position();
            // The column at the left edge stays there, whatever comes or goes before it.
            const left = columns.length ? Math.min(columns.length - 1, Math.floor(board.contentX / columnWidth)) : -1;
            const anchor = left < 0 ? "" : rows[columns[left].head]?.doc ?? "";
            const offset = board.contentX - Math.max(0, left) * columnWidth;
            const contentX = board.contentX;
            // From the mode itself: `planning` and `sheeted` may not have followed it yet.
            rows = mode === "blocks" ? Logic.plan(course, app.displayed, trees, app.opened)
                : mode === "thumbnails" ? Logic.sheet(course, app.displayed, trees, app.closedGroups)
                : Logic.overview(course, app.displayed, trees, app.expanded);
            branches = mode === "thumbnails" ? [] : Logic.branches(course, app.displayed, trees);
            for (const view of views()) {
                const path = view.headRow?.doc;
                view.restore(before[moves[path] ?? path] ?? 0);
            }
            const now = columns.findIndex(column => {
                const path = rows[column.head].doc;
                return (moves[path] ?? path) === anchor;
            });
            board.contentX = Math.max(0, Math.min(now < 0 ? contentX : now * columnWidth + offset,
                board.contentWidth - board.width));
            moves = {};
            app.prioritize();
            return;
        }
        scrolls[shownDoc] = single.position();
        shownDoc = app.doc;
        // Without an active presentation, everything that could be read is offered.
        const documents = shownDoc ? app.presentations.filter(item => item.path === shownDoc)
            : app.presentations;
        rows = Logic.flatten(course, documents, trees, app.expanded);
        branches = Logic.branches(course, documents, trees);
        single.restore(scrolls[shownDoc] ?? 0);
        app.prioritize();
    }

    // Another mode: other rows, from the top, the selection brought back into view.
    // Once everything that depends on the mode has followed it.
    onModeChanged: Qt.callLater(showMode)
    function showMode() {
        if (!columnar || !visible)
            return;
        renaming = null;
        cancelDrag();
        rebuild();
        for (const view of views())
            view.restore(0);
        reveal();
    }

    // The row the cursor is on: the shown part when its slide is unfolded, else the node itself.
    function indexOfSelection() {
        const cursor = app.selection.includes(app.lead) ? app.lead : app.primary;
        let whole = rows.findIndex(row => row.doc === app.doc && row.id === cursor);
        // The opening slide under a folded Cover is that row.
        if (whole < 0)
            whole = rows.findIndex(row => row.doc === app.doc && row.kind === "cover" && row.target === cursor);
        // Not shown in this mode: what holds it, else its presentation.
        if (whole < 0 && (planning || sheeted) && cursor) {
            whole = rows.findIndex(row => row.doc === app.doc && row.kind === "run" && row.ids.includes(cursor));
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
        if (!planning && !sheeted || !data)
            return false;
        const shown = id => rows.some(row => row.doc === app.doc && (row.id === id
            || row.kind === "cover" && row.target === id
            || row.kind === "run" && row.ids.includes(id) && row.ids.every(item => app.selection.includes(item))));
        return app.selection.includes("title") && !shown("title")
            || Logic.outermost(data.tree, app.selection).some(node => !shown(node.id));
    }

    function isSelected(row) {
        if (row?.kind === "run")
            return row.doc === app.doc && row.ids.every(id => app.selection.includes(id));
        if (!row || row.doc !== app.doc || !app.selection.includes(row.id))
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
        if (!visible || !sheeted && thumbWidth <= 0)
            return result;
        for (const view of views()) {
            const range = view.onScreen ? view.visibleRange() : null;
            if (!range)
                continue;
            for (let i = Math.max(view.first, range.first - 2); i <= Math.min(view.first + view.count - 1, range.last + 6); ++i) {
                const row = rows[i];
                if (row?.slide && row.kind !== "document")
                    (result[row.doc] || (result[row.doc] = new Set())).add(row.slide.hash);
            }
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
        const skipped = extend || sheeted ? ["course", "cover", "document"] : ["course", "cover"];
        while (index >= 0 && index < rows.length && skipped.includes(rows[index].kind))
            index += step;
        if (index < 0 || index >= rows.length)
            return;
        app.select(rows[index], extend ? "range" : "single", rows);
        showRow(index);
    }

    // ↑ and ↓ among thumbnails: a line at a time.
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
        else if (sheeted && row?.group && row.open === (event.key === Qt.Key_Left)
                && (event.key === Qt.Key_Left || event.key === Qt.Key_Right))
            root.app.toggle(row);
        else if (sheeted && (event.key === Qt.Key_Left || event.key === Qt.Key_Right))
            root.moveCursor(event.key === Qt.Key_Left ? -1 : 1, shift);
        else if (sheeted && (event.key === Qt.Key_Up || event.key === Qt.Key_Down))
            root.moveLine(event.key === Qt.Key_Up ? -1 : 1, shift);
        else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down)
            root.moveCursor(event.key === Qt.Key_Up ? -1 : 1, shift);
        else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && row) {
            if (row.expandable && !(columnar && row.kind === "document" && !row.local)
                        && row.open === (event.key === Qt.Key_Left))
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

    // The entries that make sense for what is selected.
    function menuEntries() {
        const data = backend.trees[app.doc];
        const nodes = data ? Logic.outermost(data.tree, app.selection) : [];
        const one = app.selection.length === 1 && nodes.length === 1 ? nodes[0] : null;
        const many = nodes.length > 0;
        const held = app.clipboard !== null;
        const groups = [
            [
                {text: "New slide here", glyph: "󰐕", shortcut: "Ctrl+N", run: () => app.newSlide()}
            ], [
                many && {text: "Cut", glyph: "󰆐", shortcut: "Ctrl+X", run: () => app.copy(true)},
                many && {text: "Copy", glyph: "󰆏", shortcut: "Ctrl+C", run: () => app.copy(false)},
                held && {text: many ? "Paste" : "Paste at the end", glyph: "󰆒", shortcut: "Ctrl+V",
                    run: () => app.paste(false)},
                held && ["block", "section"].includes(one?.kind)
                    && {text: "Paste inside", glyph: "󰆒", run: () => app.paste(true)},
                many && {text: "Duplicate", glyph: "󰆑", shortcut: "Ctrl+D", run: () => app.operate("duplicate", {})}
            ], many ? [
                {text: "Move up", glyph: "󰁝", shortcut: "Alt+↑", run: () => app.shift(-1)},
                {text: "Move down", glyph: "󰁅", shortcut: "Alt+↓", run: () => app.shift(1)}
            ] : [], many ? [
                {text: "Group into a block", glyph: "󰉗", shortcut: "Ctrl+G", run: () => app.group()},
                renamable(one) && {text: "Rename", glyph: "󰑕", shortcut: "F2", run: () => root.editName()},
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

    function startDrag(row) {
        dragDoc = row.doc;
        dragIds = app.selection.filter(id => id !== "doc" && id !== "title");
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
        dropIndex = -1;
        lineIndex = -1;
        dropProblem = null;
        dragCancelled();
    }

    // The view under the pointer. The single tree takes it wherever it is sideways.
    function viewUnderPointer() {
        return views().find(view => {
            const at = root.mapToItem(view, pointer.x, pointer.y);
            return !columnar || at.x >= 0 && at.x < view.width;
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
        const part = rows[index]?.kind === "part";
        while (rows[index]?.kind === "part")
            index--;
        const row = rows[index];
        if (!row || ["course", "cover", "title"].includes(row.kind))
            return;
        const data = backend.trees[row.doc];
        const source = backend.trees[dragDoc];
        if (!data || !source)
            return;
        const same = row.doc === dragDoc;
        const dragged = Logic.outermost(source.tree, dragIds);
        if (!dragged.length)
            return;
        // A run is its slides: before the first of them or after the last.
        let aim = row.kind === "run" ? row.ids[ratio < 0.5 ? 0 : row.ids.length - 1] : row.id;
        let node = row.kind === "document" ? data.tree : row.kind === "run" ? Logic.find(data.tree, aim) : row.node;
        let where;
        // Among thumbnails a section is its title slide: a drop goes before the section, or after
        // that slide.
        if (sheeted && row.kind === "section") {
            where = ratio < 0.5 ? "before" : "after";
            if (where === "after") {
                node = node.children[0];
                aim = node.id;
            }
        } else if (row.kind === "run")
            where = ratio < 0.5 ? "before" : "after";
        else if (row.kind === "document")
            where = "inside";
        else if (row.kind === "slide")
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
        if (same && !dragCopy && row.kind !== "document" && dragged.some(item => Logic.find(item, row.id)))
            problem = dragged.length === 1 && dragged[0].id === row.id && where !== "inside" ? null
                : "A branch cannot go into itself";
        if (problem === null)
            return;
        dropIndex = index;
        dropTarget = row.kind === "document" ? "doc" : aim;
        dropDoc = same ? "" : row.doc;
        dropWhere = where;
        dropProblem = problem;
        if (row.kind === "document") {
            // The line is under the last row of the presentation.
            let last = index;
            while (rows[last + 1]?.doc === row.doc)
                last++;
            lineIndex = last;
            lineDepth = row.depth + 1;
            lineBelow = true;
        } else {
            // A thumbnail takes the line on its side; a block, after it, under its last slide.
            lineIndex = where === "before" || sheeted && !row.group ? index : lastUnder(index);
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
            where: row.kind === "document" ? "after" : where});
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
            const edge = 40;
            let moved = false;
            if (root.columnar) {
                const x = root.pointer.x;
                const sideways = x < edge ? -14 : x > board.width - edge ? 14 : 0;
                const before = board.contentX;
                board.contentX = Math.max(0, Math.min(board.contentWidth - board.width, before + sideways));
                moved = board.contentX !== before;
            }
            const view = root.viewUnderPointer();
            if (view) {
                const y = root.mapToItem(view, root.pointer.x, root.pointer.y).y - view.headerHeight;
                const step = y < edge ? -14 : y > view.view.height - edge ? 14 : 0;
                // Over the header of a column nothing scrolls: the drop is on the document.
                if (step && !(root.columnar && y < 0))
                    moved = view.scrollBy(step) || moved;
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

    Rectangle {
        id: header
        width: parent.width
        height: Shared.Config.tabHeight + Shared.Config.compactSpacing
        color: Shared.Config.surfaceHeader
        ViewControl {
            id: modeControl
            visible: root.columnar
            anchors.left: parent.left
            anchors.leftMargin: Shared.Config.compactSpacing
            anchors.verticalCenter: parent.verticalCenter
            mode: root.mode
            onModeChosen: mode => root.app.setMode(mode)
        }
        Shared.PanelHeader {
            objectName: "structureHeader"
            anchors.left: root.columnar ? modeControl.right : parent.left
            anchors.right: parent.right
            anchors.margins: Shared.Config.compactSpacing
            anchors.leftMargin: root.columnar ? Shared.Config.controlSpacing : 0
            // On the line of the other headers, under the same margin.
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 0
            height: Shared.Config.tabHeight
            title: root.columnar ? "Overview" : "Structure"
            glyph: ""
            actions: [
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: root.folded ? "\ueb95" : "\ueac5"
                    tooltip: root.folded ? "Unfold all" : "Fold all"
                    visible: !root.sheeted
                    enabled: root.planning || root.branches.length > 0
                    onClicked: root.planning ? root.app.openAll(root.folded)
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
        visible: !root.columnar
        pane: root
        // Empty in Overview: hidden, its name field would still take the keyboard from the column's.
        count: root.columnar ? 0 : root.rows.length
        thumbWidth: root.thumbWidth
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
        visible: root.columnar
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
                model: root.columnar ? root.columns.length : 0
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
                        sourceComponent: root.sheeted ? sheetColumn : treeColumn
                    }
                    Component {
                        id: treeColumn
                        StructureTree {
                            objectName: "column"
                            pane: root
                            head: column.span.head
                            first: column.span.head + 1
                            count: column.span.count
                            lifted: 2           // the course and the document
                            thumbWidth: root.thumbWidth
                            onScreen: column.x + column.width > board.contentX
                                && column.x < board.contentX + board.width
                        }
                    }
                    Component {
                        id: sheetColumn
                        ContactSheet {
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
        visible: root.columnar && root.app.presentations.length > 0 && root.app.displayed.length === 0
        anchors.centerIn: parent
        text: "No presentation shown: choose some in Project"
        color: Shared.Config.textMuted
    }

    Rectangle {
        visible: root.dragging
        x: root.pointer.x + 14
        y: root.pointer.y + 8
        width: ghost.implicitWidth + 16
        height: 24
        color: Shared.Config.surfaceControl
        border.color: Shared.Config.accent
        Shared.Caption {
            id: ghost
            objectName: "dragLabel"
            anchors.centerIn: parent
            text: root.dropProblem || (root.dragCopy ? "Copy " : "Move ") + root.dragIds.length
                + (root.dragIds.length === 1 ? " item" : " items")
                + (root.dropDoc ? " to " + root.app.documentLabel(root.dropDoc) : "")
                + (root.dragCopy ? "" : " · Ctrl to copy")
            color: root.dropProblem ? Shared.Config.danger : Shared.Config.textPrimary
        }
    }

    Shared.ActionMenu {
        id: menu
        parent: root
        implicitWidth: 240
    }
}
