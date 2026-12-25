pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The Thumbnails mode of a StructurePane: the slides of the presentations shown, one after the other,
// in as many columns as the width holds, each block starting a grid under its header. It offers the pane
// what a StructureTree does; the pane keeps the model, the selection, the drag and the operations. Only
// the lines on screen exist.
Item {
    id: root

    required property var pane
    readonly property var app: pane.app
    // What the pane asks of any of its views.
    readonly property int first: 0
    readonly property int count: pane.rows.length
    readonly property int head: -1
    readonly property var headRow: null
    readonly property int headerHeight: 0
    readonly property bool onScreen: true
    readonly property alias view: list

    readonly property int margin: 12
    readonly property int gap: 8
    readonly property int headingHeight: 32
    readonly property int groupHeight: 26
    readonly property int breakHeight: 12       // above the slides that follow a block without being in it
    readonly property int minimumCell: 180
    readonly property int columns: Math.max(1, Math.floor((width - 2 * margin + gap) / (minimumCell + gap)))
    readonly property int cellWidth: Math.max(1, Math.floor((width - 2 * margin - (columns - 1) * gap) / columns))

    // {head: row} for a presentation or a block, {cells: [rows]} for a line of slides.
    readonly property var lines: {
        const result = [];
        let cells = null;
        let within = "";        // the block of the slides or header last listed
        pane.rows.forEach((row, index) => {
            if (row.column || row.group) {
                result.push({head: index, group: row.group === true});
                cells = null;
                within = row.group ? row.key : "";
                return;
            }
            if (!cells || cells.length === columns || row.within !== within) {
                cells = [];
                result.push({cells, apart: within !== "" && row.within === ""});
                within = row.within;
            }
            cells.push(index);
        });
        return result;
    }
    // The slide at the top, kept there when the number of columns changes.
    property int anchor: -1

    function lineOf(index) {
        return lines.findIndex(line => line.head === index || line.cells?.includes(index));
    }

    function rowsOf(line) {
        return line.cells ?? [line.head];
    }

    function cellAt(x) {
        return Math.max(0, Math.min(columns - 1, Math.floor((x - margin + gap / 2) / (cellWidth + gap))));
    }

    function tint(row) {
        return row?.tint === undefined ? "transparent" : pane.tints[row.tint % pane.tints.length];
    }

    // Whether a point of a line is on the triangle of a block.
    function onFold(row, x) {
        return row.group === true && x >= margin && x <= margin + 28;
    }

    // The row under a point, -1 between or after the cells.
    function indexAt(x, y) {
        const line = lines[list.indexAt(1, list.contentY + y)];
        if (!line)
            return -1;
        if (!line.cells)
            return line.head;
        const at = cellAt(x);
        const inside = x - margin - at * (cellWidth + gap);
        return inside >= 0 && inside <= cellWidth ? line.cells[at] ?? -1 : -1;
    }

    // What a drop at this point aims at: a row and how far across it, or null. Under everything is
    // the end of the last presentation.
    function aim(x, y) {
        if (y < 0 || y > height || !lines.length)
            return null;
        const line = lines[list.indexAt(1, list.contentY + y)];
        if (!line) {
            const last = [...lines].reverse().find(item => !item.cells);
            return last ? {index: last.head, ratio: 0.5} : null;
        }
        if (!line.cells) {
            // A block is aimed at from above, within or below, as in the other modes.
            const item = list.itemAtIndex(lines.indexOf(line));
            return {index: line.head, ratio: line.group && item ? (list.contentY + y - item.y) / item.height : 0.5};
        }
        const at = Math.min(cellAt(x), line.cells.length - 1);
        return {index: line.cells[at], ratio: (x - margin - at * (cellWidth + gap)) / cellWidth};
    }

    function itemAt(index) {
        const item = list.itemAtIndex(lineOf(index));
        return item?.cellOf(index) ?? null;
    }

    function visibleRange() {
        if (!lines.length || list.height <= 0)
            return null;
        const top = list.indexAt(1, list.contentY + 1);
        const bottom = list.indexAt(1, list.contentY + list.height - 1);
        const last = lines[bottom < 0 ? lines.length - 1 : bottom];
        return {first: rowsOf(lines[Math.max(0, top)])[0], last: rowsOf(last)[rowsOf(last).length - 1]};
    }

    // The row one line above or under, at the same column when it has one.
    function neighbour(index, direction) {
        let at = lineOf(index);
        if (at < 0)
            return -1;
        const column = lines[at].cells?.indexOf(index) ?? 0;
        do
            at += direction;
        while (lines[at] && !lines[at].cells);
        const cells = lines[at]?.cells;
        return cells ? cells[Math.min(column, cells.length - 1)] : -1;
    }

    function show(index) {
        const at = lineOf(index);
        if (at >= 0)
            list.positionViewAtIndex(at, pane.rows[index]?.column ? ListView.Beginning : ListView.Contain);
    }

    function position() {
        return list.contentY - list.originY;
    }
    function restore(y) {
        list.fit();
        list.forceLayout();
        list.contentY = list.originY + Math.max(0, Math.min(y, list.contentHeight - list.height));
    }

    function scrollBy(step) {
        const before = list.contentY;
        list.contentY = Math.max(list.originY,
            Math.min(list.originY + Math.max(0, list.contentHeight - list.height), list.contentY + step));
        return list.contentY !== before;
    }

    onColumnsChanged: {
        const kept = anchor;
        Qt.callLater(() => {
            list.forceLayout();
            const at = root.lineOf(kept);
            if (at >= 0)
                list.positionViewAtIndex(at, ListView.Beginning);
            root.app.prioritize();
        });
    }
    onLinesChanged: list.fit()

    ListView {
        id: list
        objectName: "sheetList"
        anchors.fill: parent
        clip: true
        // A count, so that the lines and the scroll outlive a rebuild of the rows.
        function fit() {
            if (model === root.lines.length)
                return;
            const at = contentY - originY;
            model = root.lines.length;
            forceLayout();
            contentY = originY + Math.max(0, Math.min(at, contentHeight - height));
        }
        Component.onCompleted: fit()
        boundsBehavior: Flickable.StopAtBounds
        interactive: false
        cacheBuffer: 200
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        onContentYChanged: {
            const at = indexAt(1, contentY + 1);
            if (at >= 0 && root.lines[at])
                root.anchor = root.rowsOf(root.lines[at])[0];
            root.app.prioritize();
        }
        onHeightChanged: root.app.prioritize()
        // Lines take other heights as the shapes of the slides are learnt: others come on screen.
        onContentHeightChanged: root.app.prioritize()
        Keys.onPressed: event => root.pane.handleKey(event)
        Keys.onReleased: event => {
            if (event.key === Qt.Key_Control && root.pane.dragging)
                root.pane.setCopy(false);
        }

        delegate: Item {
            id: line
            required property int index
            readonly property var entry: root.lines[index] ?? ({cells: []})
            readonly property var headRow: entry.cells ? null : root.pane.rows[entry.head] ?? null
            // The shape of the slides of this presentation, as its pictures show it.
            readonly property real ratio: root.pane.ratios[root.pane.rows[entry.cells?.[0]]?.doc] ?? 16 / 9
            width: list.width
            readonly property int lead: entry.apart ? root.breakHeight : 0
            height: entry.cells ? Math.round(root.cellWidth / ratio) + root.gap + lead
                : entry.group ? root.groupHeight : root.headingHeight

            function cellOf(index) {
                if (!entry.cells)
                    return index === entry.head ? line : null;
                return cells.itemAt(entry.cells.indexOf(index));
            }

            // The presentation the slides under it belong to.
            Rectangle {
                id: heading
                visible: !!line.headRow && !line.entry.group
                anchors.fill: parent
                readonly property bool active: !!line.headRow && line.headRow.doc === root.app.doc
                readonly property bool selected: !!line.headRow && root.pane.isSelected(line.headRow)
                color: selected ? Shared.Config.accentSurface
                    : root.pane.dragging && root.pane.dropIndex === line.entry.head && !root.pane.dropProblem
                        ? Shared.Config.buttonHover
                    : Shared.Config.surfaceHeader
                Rectangle {
                    visible: heading.active
                    width: parent.width
                    height: 2
                    color: Shared.Config.accent
                }
                Shared.Caption {
                    anchors.left: parent.left
                    anchors.leftMargin: root.margin
                    anchors.right: total.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.headRow?.heading ?? ""
                    font.bold: true
                    color: heading.active ? Shared.Config.accent : Shared.Config.textPrimary
                }
                Shared.Caption {
                    id: total
                    anchors.right: parent.right
                    anchors.rightMargin: root.margin
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.headRow?.slides === null || line.headRow?.slides === undefined ? ""
                        : Logic.slidesText(line.headRow.slides, line.headRow.hiddenSlides)
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
            }

            // A block: its title and what it holds, a click on the triangle closing it.
            Rectangle {
                id: group
                objectName: "sheetGroup"
                readonly property var row: line.entry.group ? line.headRow : null
                readonly property bool selected: !!row && root.pane.isSelected(row)
                readonly property alias title: groupTitle.text
                readonly property alias count: groupCount.text
                visible: !!row
                x: root.margin
                width: line.width - 2 * root.margin
                height: parent.height - 2
                color: selected ? Shared.Config.accentSurface
                    : root.pane.dragging && root.pane.dropIndex === line.entry.head && !root.pane.dropProblem
                        ? Shared.Config.buttonHover
                    : root.pane.hoverIndex === line.entry.head ? Shared.Config.surfaceHover
                    : Qt.alpha(root.tint(row), 0.14)

                Rectangle {
                    width: 3
                    height: parent.height
                    color: root.tint(group.row)
                }
                Shared.Caption {
                    id: groupFold
                    x: 8
                    width: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: group.row?.open ? "▼" : "▶"
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
                Shared.Caption {
                    id: groupTitle
                    anchors.left: groupFold.right
                    anchors.leftMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(0, Math.min(implicitWidth, parent.width - x - groupCount.width - 16))
                    text: group.row?.title ?? ""
                    font.bold: true
                    color: Shared.Config.structureBlock
                }
                Shared.Caption {
                    id: groupCount
                    anchors.left: groupTitle.right
                    anchors.leftMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: group.row ? Logic.slidesText(group.row.count, group.row.hidden) : ""
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
                Rectangle {
                    objectName: "insertionLine"
                    visible: !!group.row && root.pane.dragging && root.pane.lineIndex === line.entry.head
                        && !root.pane.dropProblem && root.pane.dropWhere !== "inside"
                    y: root.pane.lineBelow ? parent.height - height : 0
                    width: parent.width
                    height: 2
                    color: Shared.Config.accent
                }
            }

            // What a block holds, told by its colour at the left.
            Rectangle {
                objectName: "sheetBand"
                visible: !!line.entry.cells && root.pane.rows[line.entry.cells[0]]?.within !== ""
                x: root.margin - 7
                width: 3
                height: parent.height
                color: root.tint(root.pane.rows[line.entry.cells?.[0]])
            }

            Repeater {
                id: cells
                model: line.entry.cells?.length ?? 0
                delegate: Rectangle {
                    id: cell
                    required property int index
                    readonly property int at: line.entry.cells?.[index] ?? -1
                    readonly property var row: root.pane.rows[at] ?? null
                    readonly property var images: row?.slide
                        ? root.pane.backend.thumbs[row.doc]?.[row.slide.hash] ?? [] : []
                    readonly property bool selected: root.pane.isSelected(row)
                    // Carried along by a selected section or block.
                    readonly property bool covered: !selected && !!row && row.doc === root.app.doc
                        && root.pane.covered[row.id] === true
                    readonly property bool cut: !!row && row.doc === root.app.clipboard?.doc
                        && root.app.cutIds.includes(row.id)
                    objectName: "sheetCell"
                    x: root.margin + index * (root.cellWidth + root.gap)
                    y: line.lead + root.gap / 2
                    width: root.cellWidth
                    height: line.height - line.lead - root.gap
                    color: Shared.Config.surfaceRaised
                    border.width: selected || covered ? 2 : 1
                    border.color: selected ? Shared.Config.accent : covered ? Shared.Config.accentHover
                        : root.pane.hoverIndex === at ? Shared.Config.textMuted : Shared.Config.border
                    opacity: cut ? 0.45 : row?.node?.hidden ? 0.4 : 1

                    Image {
                        objectName: "thumbnail"
                        anchors.fill: parent
                        anchors.margins: parent.border.width
                        source: cell.images.length ? "file://" + cell.images[0] : ""
                        asynchronous: true
                        fillMode: Image.PreserveAspectFit
                        sourceSize.width: 480
                        onStatusChanged: if (status === Image.Ready && implicitHeight > 0)
                            root.pane.shaped(cell.row.doc, implicitWidth / implicitHeight)
                    }
                    Shared.Caption {
                        anchors.centerIn: parent
                        visible: !cell.images.length
                        text: "…"
                        color: Shared.Config.textMuted
                    }
                    Rectangle {
                        visible: cell.images.length > 1
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        width: several.implicitWidth + 6
                        height: several.implicitHeight
                        color: Shared.Config.surface
                        Shared.Caption {
                            id: several
                            x: 3
                            text: "×" + cell.images.length
                            font.pixelSize: Shared.Config.popupFontMini
                        }
                    }
                    Rectangle {
                        objectName: "insertionLine"
                        visible: root.pane.dragging && root.pane.lineIndex === cell.at && !root.pane.dropProblem
                        x: root.pane.lineBelow ? parent.width + 3 : -5
                        width: 2
                        height: parent.height
                        color: Shared.Config.accent
                    }
                }
            }
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: list
        anchors.rightMargin: 10
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        preventStealing: true
        property point origin: Qt.point(0, 0)
        property var pressedRow: null
        property bool deferred: false
        property bool toggling: false       // Ctrl on a selected slide: taken out on release, not dragged

        cursorShape: !root.pane.dragging ? Qt.ArrowCursor : root.pane.dropProblem ? Qt.ForbiddenCursor
            : root.pane.dragCopy ? Qt.DragCopyCursor : Qt.ClosedHandCursor

        Connections {
            target: root.pane
            function onDragCancelled() {
                mouseArea.pressedRow = null;
                mouseArea.deferred = false;
            }
        }

        onPressed: mouse => {
            list.forceActiveFocus();
            origin = Qt.point(mouse.x, mouse.y);
            deferred = false;
            toggling = false;
            const row = root.pane.rows[root.indexAt(mouse.x, mouse.y)] ?? null;
            pressedRow = row;
            if (!row)
                return;
            if (mouse.button === Qt.LeftButton && root.onFold(row, mouse.x)) {
                root.app.toggle(row);
                pressedRow = null;
                return;
            }
            const selected = root.pane.isSelected(row);
            if (mouse.button === Qt.RightButton) {
                if (!selected)
                    root.app.select(row, "single", root.pane.rows);
                root.pane.openMenu(mouseArea, mouse.x, mouse.y);
            } else if (mouse.modifiers & Qt.ControlModifier) {
                if (selected)
                    deferred = toggling = true;
                else
                    root.app.select(row, "toggle", root.pane.rows);
            } else if (mouse.modifiers & Qt.ShiftModifier) {
                root.app.select(row, "range", root.pane.rows);
            } else if (selected) {
                deferred = true;        // pressing inside a selection may start dragging all of it
            } else {
                root.app.select(row, "single", root.pane.rows);
            }
        }
        onPositionChanged: mouse => {
            root.pane.hoverIndex = root.indexAt(mouse.x, mouse.y);
            if (!(pressedButtons & Qt.LeftButton) || !pressedRow)
                return;
            if (!root.pane.dragging) {
                if (Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) < 10
                        || ["document", "title"].includes(pressedRow.kind) || !root.pane.isSelected(pressedRow))
                    return;
                root.pane.startDrag(pressedRow);
            }
            root.pane.dragTo(mapToItem(root.pane, mouse.x, mouse.y), !!(mouse.modifiers & Qt.ControlModifier));
        }
        onReleased: mouse => {
            if (root.pane.dragging)
                root.pane.drop(!!(mouse.modifiers & Qt.ControlModifier));
            else if (deferred && pressedRow)
                root.app.select(pressedRow, toggling ? "toggle" : "single", root.pane.rows);
            pressedRow = null;
        }
        onCanceled: root.pane.cancelDrag()
        onExited: root.pane.hoverIndex = -1
        onWheel: wheel => root.scrollBy(-(wheel.pixelDelta.y || wheel.angleDelta.y * 0.65))
        onDoubleClicked: mouse => {
            const row = root.pane.rows[root.indexAt(mouse.x, mouse.y)] ?? null;
            if (mouse.button !== Qt.LeftButton || !row || root.onFold(row, mouse.x))
                return;
            deferred = false;
            if (row.group)
                root.app.toggle(row);
            else
                root.app.focusEditor();
        }
    }
}
