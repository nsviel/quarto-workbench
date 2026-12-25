pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// Lectures, sections, blocks and slides: in Edit mode one tree of the active presentation, with
// thumbnails; in Overview one column per presentation. Both are StructureTree views of such rows.
Item {
    id: root

    required property var backend
    required property var app
    property var rows: []
    property int thumbWidth: 128
    readonly property int indent: 18
    readonly property color guide: Shared.Config.border

    // Drag state: the rows being moved and where they would land.
    property var dragIds: []
    property string dragDoc: ""
    property int dropIndex: -1
    property int hoverIndex: -1
    property string dropWhere: ""
    property point pointer: Qt.point(0, 0)      // in the pane
    readonly property bool dragging: dragIds.length > 0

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
    readonly property bool folded: branches.length > 0 && branches.every(key => app.expanded[key] === false)

    // The row whose name is being typed: {doc, id}, or null.
    property var renaming: null
    readonly property int renamingIndex: renaming
        ? rows.findIndex(row => row.doc === renaming.doc && row.id === renaming.id) : -1
    signal nameRequested()

    function renamable(row) {
        return !!row && ["slide", "section", "block"].includes(row.kind);
    }

    function editName() {
        const index = rows.findIndex(row => row.doc === app.doc && row.id === app.primary && row.kind !== "part");
        const row = rows[index];
        if (!renamable(row))
            return;
        showRow(index);
        renaming = {doc: row.doc, id: row.id};
        nameRequested();
    }

    Rectangle {
        z: -1
        anchors.fill: parent
        color: Shared.Config.surfacePanel
    }

    // --- Views ----------------------------------------------------------------------------------

    function views() {
        if (!columnar)
            return [single];
        const result = [];
        for (let i = 0; i < repeater.count; ++i)
            result.push(repeater.itemAt(i).tree);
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
            const column = view.parent;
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
            rows = Logic.overview(course, app.presentations, trees, app.expanded);
            branches = Logic.branches(course, app.presentations, trees);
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
    }

    // The row the cursor is on: the shown part when its slide is unfolded, else the node itself.
    function indexOfSelection() {
        const whole = rows.findIndex(row => row.doc === app.doc && row.id === app.primary);
        const shown = whole < 0 || app.currentPart < 0 ? -1
            : rows.findIndex((row, at) => at > whole && row.doc === app.doc && row.id === app.primary
                && row.part === app.currentPart);
        return shown < 0 ? whole : shown;
    }

    function isSelected(row) {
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

    // Slides of the rows on screen, so that their thumbnails are captured first.
    function visibleSlides() {
        const result = [];
        const view = viewOf(rows.findIndex(row => row.doc === app.doc));
        if (!view)
            return result;
        const first = Math.max(view.first, view.indexAt(view.headerHeight + 4));
        for (let i = first; i < rows.length && result.length < 24; ++i) {
            const row = rows[i];
            if (row.doc === app.doc && row.slide && row.kind !== "part")
                result.push(row.id);
        }
        return result;
    }

    function focusTree() {
        (viewOf(indexOfSelection()) ?? views()[0])?.view.forceActiveFocus();
    }

    function moveCursor(step, extend) {
        let index = indexOfSelection() + step;
        while (index >= 0 && index < rows.length && ["course", "cover"].includes(rows[index].kind))
            index += step;
        if (index < 0 || index >= rows.length)
            return;
        app.select(rows[index], extend ? "range" : "single", rows);
        showRow(index);
    }

    function handleKey(event) {
        const control = event.modifiers & Qt.ControlModifier;
        const alt = event.modifiers & Qt.AltModifier;
        const shift = event.modifiers & Qt.ShiftModifier;
        const row = root.rows[root.indexOfSelection()];
        event.accepted = true;
        if (alt && (event.key === Qt.Key_Up || event.key === Qt.Key_Down))
            root.app.shift(event.key === Qt.Key_Up ? -1 : 1);
        else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down)
            root.moveCursor(event.key === Qt.Key_Up ? -1 : 1, shift);
        else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && row) {
            if (row.expandable && !(columnar && row.kind === "document")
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

    function openMenu(anchor, x, y) {
        menu.openAt(anchor, x, y);
    }

    // --- Drag and drop --------------------------------------------------------------------------

    function startDrag(row) {
        dragDoc = row.doc;
        dragIds = app.selection.filter(id => id !== "doc" && id !== "title");
    }

    function dragTo(point) {
        pointer = point;
        updateDrop();
    }

    function cancelDrag() {
        dragIds = [];
        dropIndex = -1;
    }

    // The view under the pointer. The single tree takes it wherever it is sideways.
    function viewUnderPointer() {
        return views().find(view => {
            const at = root.mapToItem(view, pointer.x, pointer.y);
            return !columnar || at.x >= 0 && at.x < view.width;
        }) ?? null;
    }

    function updateDrop() {
        dropIndex = -1;
        const view = viewUnderPointer();
        if (!view)
            return;
        const y = root.mapToItem(view, pointer.x, pointer.y).y;
        const index = view.indexAt(y);
        let row = rows[index];
        const item = view.itemAt(index);
        if (!row || !item || ["course", "cover", "title"].includes(row.kind))
            return;
        if (row.doc === dragDoc && dragIds.includes(row.id))
            return;
        const ratio = view.mapToItem(item, 0, y).y / item.height;
        // Under an unfolded slide or on one of its parts, the drop is after the whole of it.
        if (row.kind === "part" || row.kind === "slide" && row.expandable && row.open && ratio >= 0.5) {
            let last = index;
            while (rows[last + 1]?.kind === "part" && rows[last + 1].doc === row.doc
                    && rows[last + 1].id === row.id)
                last++;
            dropIndex = last;
            dropWhere = "after";
            return;
        }
        dropIndex = index;
        dropWhere = row.kind === "document" ? "inside"
            : row.kind === "slide" ? (ratio < 0.5 ? "before" : "after")
            : ratio < 0.3 ? "before" : ratio > 0.75 ? "after" : "inside";
    }

    function drop(copy) {
        const row = dropIndex >= 0 ? rows[dropIndex] : null;
        const ids = dragIds;
        const source = dragDoc;
        const where = dropWhere;
        dragIds = [];
        dropIndex = -1;
        if (!row)
            return;
        app.operate(copy ? "copy" : "move", {doc: source, ids,
            dstDoc: row.doc === source ? "" : row.doc,
            target: row.kind === "document" ? "doc" : row.id,
            where: row.kind === "document" ? "after" : where});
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
            if (row && row.expandable && !row.open)
                root.app.toggle(row);
        }
    }

    Rectangle {
        id: header
        width: parent.width
        height: Shared.Config.tabHeight + Shared.Config.compactSpacing
        color: Shared.Config.surfaceHeader
        Shared.PanelHeader {
            objectName: "structureHeader"
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Shared.Config.compactSpacing
            anchors.leftMargin: 0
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
                    enabled: root.branches.length > 0
                    onClicked: root.app.foldAll(root.branches, !root.folded)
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

    Flickable {
        id: board
        anchors.fill: parent
        anchors.topMargin: header.height
        visible: root.columnar
        clip: true
        contentWidth: root.columns.length * root.columnWidth
        contentHeight: height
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
                    readonly property alias tree: columnTree
                    width: root.columnWidth
                    height: parent?.height ?? 0

                    StructureTree {
                        id: columnTree
                        objectName: "column"
                        anchors.fill: parent
                        anchors.rightMargin: Shared.Config.borderWidth
                        anchors.bottomMargin: sideways.policy === ScrollBar.AlwaysOn ? sideways.height : 0
                        pane: root
                        head: column.span.head
                        first: column.span.head + 1
                        count: column.span.count
                        lifted: 2           // the course and the document
                        thumbWidth: root.thumbWidth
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
            anchors.centerIn: parent
            text: root.dragIds.length + " item(s) · Ctrl to copy"
        }
    }

    Shared.ActionMenu {
        id: menu
        parent: root
        implicitWidth: 240
        entries: [
            {text: "New slide here", glyph: "󰐕", shortcut: "Ctrl+N", run: () => root.app.newSlide()},
            {text: "Duplicate", glyph: "󰆑", shortcut: "Ctrl+D", run: () => root.app.operate("duplicate", {})},
            {text: "Move up", glyph: "󰁝", shortcut: "Alt+↑", run: () => root.app.shift(-1)},
            {text: "Move down", glyph: "󰁅", shortcut: "Alt+↓", run: () => root.app.shift(1)},
            {separator: true},
            {text: "Group into a block", glyph: "󰉗", shortcut: "Ctrl+G", run: () => root.app.group()},
            {text: "Rename", glyph: "󰑕", shortcut: "F2", run: () => root.editName()},
            {text: "Remove block markers", glyph: "󰉖", run: () => root.app.ungroup()},
            {text: root.app.selectionCommented ? "Show slide" : "Hide slide",
                glyph: root.app.selectionCommented ? "󰈈" : "󰈉", run: () => root.app.toggleHidden()},
            {separator: true},
            {text: "Delete", glyph: "󰩹", shortcut: "Del", danger: true, run: () => root.app.operate("delete", {})}
        ]
    }
}
