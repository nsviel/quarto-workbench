pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic
import "../Wheel.js" as Wheel

// The Contact Sheet of a StructurePane, one presentation under its header: its slides in as many
// columns as the width holds, each block starting a grid under its own. It offers the pane what a
// Timeline does; the pane keeps the model, the selection, the drag and the operations. Only the
// lines on screen exist.
Item {
    id: root

    required property var pane
    readonly property var app: pane.app
    // What the pane asks of any of its views.
    property int first: 0           // the first row of the pane shown here
    property int count: 0
    property int head: -1           // the row shown as the header
    property bool onScreen: true    // a column scrolled out of the board loads no picture
    readonly property var headRow: pane.rows[head] ?? null
    readonly property int headerHeight: header.height
    readonly property alias view: list

    readonly property int margin: 10
    readonly property int gap: 8
    readonly property int groupHeight: 26
    readonly property int aboutHeight: 18      // the description of a block, under its title
    readonly property int breakHeight: 12       // above the slides that follow a block without being in it
    readonly property int minimumCell: 125    // two abreast in the narrowest column
    readonly property int columns: Math.max(1, Math.floor((width - 2 * margin + gap) / (minimumCell + gap)))
    readonly property int cellWidth: Math.max(1, Math.floor((width - 2 * margin - (columns - 1) * gap) / columns))

    // {head: row} for a block, {cells: [rows]} for a line of slides.
    readonly property var lines: {
        const result = [];
        let cells = null;
        let within = "";        // the block of the slides or header last listed
        for (let index = first; index < first + count; ++index) {
            const row = pane.rows[index];
            if (!row)
                break;
            if (row.group) {
                result.push({head: index});
                cells = null;
                within = row.key;
                continue;
            }
            if (!cells || cells.length === columns || row.within !== within) {
                cells = [];
                result.push({cells, apart: within !== "" && row.within === ""});
                within = row.within;
            }
            cells.push(index);
        }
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

    // Whether a point of a line is on the triangle of a block, or on the button of its description.
    function onFold(row, x) {
        return row.group === true && x >= margin && x <= margin + 28;
    }
    function onEdit(row, x) {
        return row.group === true && x >= width - margin - 28;
    }
    // Whether a point is on the description written under the title of a block.
    function onDescription(index, y) {
        const item = itemAt(index);
        return !!item && !!pane.rows[index]?.node?.description
            && root.mapToItem(item, 0, y).y > groupHeight;
    }

    // The row under a point, -1 between or after the cells.
    function indexAt(x, y) {
        if (y < headerHeight)
            return y >= 0 ? head : -1;
        const line = lines[list.indexAt(1, list.contentY + y - headerHeight)];
        if (!line)
            return -1;
        if (!line.cells)
            return line.head;
        const at = cellAt(x);
        const inside = x - margin - at * (cellWidth + gap);
        return inside >= 0 && inside <= cellWidth ? line.cells[at] ?? -1 : -1;
    }

    // What a drop at this point aims at: a row and how far across it, or null. The header and the
    // room under the last line are the presentation.
    function aim(x, y) {
        if (y < 0 || y > height)
            return null;
        const at = list.contentY + y - headerHeight;
        const number = y < headerHeight ? -1 : list.indexAt(1, at);
        const line = lines[number];
        if (!line)
            return {index: head, ratio: 0.5};
        if (!line.cells) {
            // A block is aimed at from above, within or below, as in the other modes.
            const item = list.itemAtIndex(number);
            return {index: line.head, ratio: item ? (at - item.y) / item.height : 0.5};
        }
        const cell = Math.min(cellAt(x), line.cells.length - 1);
        return {index: line.cells[cell], ratio: (x - margin - cell * (cellWidth + gap)) / cellWidth};
    }

    function itemAt(index) {
        if (index === head)
            return header;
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
            list.positionViewAtIndex(at, ListView.Contain);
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

    // While dragging near an edge. Over the header nothing scrolls: the drop is on the document.
    function edgeScroll(x, y) {
        const at = y - headerHeight;
        const step = at < 40 ? -14 : at > list.height - 40 ? 14 : 0;
        return step && y >= 0 ? scrollBy(step) : false;
    }

    // As in a Timeline: a sideways wheel moves across the columns.
    function wheel(event) {
        if (!pane.scrollColumns(event))
            scrollBy(-Wheel.distance(Wheel.input(event)).y);
    }

    property int pendingAnchor: -1
    function restoreColumnAnchor() {
        if (!list)
            return;
        list.forceLayout();
        const at = lineOf(pendingAnchor);
        if (at >= 0)
            list.positionViewAtIndex(at, ListView.Beginning);
        app.prioritize();
    }
    onColumnsChanged: {
        pendingAnchor = anchor;
        Qt.callLater(restoreColumnAnchor);
    }
    onLinesChanged: list.fit()

    ColumnHeader {
        id: header
        width: parent.width
        pane: root.pane
        head: root.head
        keyboard: list
    }

    ListView {
        id: list
        objectName: "sheetList"
        anchors.fill: parent
        anchors.topMargin: root.headerHeight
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
                : root.groupHeight + (headRow?.node?.description ? root.aboutHeight : 0)

            readonly property Item dragHeader: group

            function cellOf(index) {
                if (!entry.cells)
                    return index === entry.head ? line : null;
                return cells.itemAt(entry.cells.indexOf(index));
            }

            // A block: its title and what it holds, a click on the triangle closing it.
            Rectangle {
                id: group
                objectName: "sheetGroup"
                readonly property var row: line.headRow
                readonly property bool selected: !!row && root.pane.isSelected(row)
                readonly property alias title: groupTitle.text
                readonly property alias count: groupCount.text
                visible: !!row
                x: root.margin
                width: line.width - 2 * root.margin
                height: parent.height - 2
                color: selected ? Shared.Config.accentSurface
                    : root.pane.dragging && root.pane.dropIndex === line.entry.head && !root.pane.dropProblem
                        ? Shared.Config.dropTargetSurface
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
                    y: (root.groupHeight - 2 - height) / 2
                    width: 14
                    text: group.row?.open ? "▼" : "▶"
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
                Shared.Caption {
                    id: groupTitle
                    anchors.left: groupFold.right
                    anchors.leftMargin: 4
                    anchors.verticalCenter: groupFold.verticalCenter
                    width: Math.max(0, Math.min(implicitWidth, parent.width - x - groupCount.width - 44))
                    text: group.row?.title ?? ""
                    font.bold: true
                    color: Shared.Config.structureBlock
                }
                Shared.Caption {
                    id: groupCount
                    anchors.left: groupTitle.right
                    anchors.leftMargin: 8
                    anchors.verticalCenter: groupFold.verticalCenter
                    text: group.row ? Logic.blockCount(group.row.node, root.app.renderNumbering(group.row.doc)) : ""
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
                Shared.Caption {
                    objectName: "editDescription"
                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: groupFold.verticalCenter
                    text: "󰦨"
                    font.family: Shared.Config.iconFontFamily
                    color: group.row?.node?.description ? Shared.Config.textSecondary : Shared.Config.textDim
                }
                Shared.Caption {
                    id: groupAbout
                    objectName: "blockDescription"
                    visible: text !== ""
                    x: groupTitle.x
                    y: root.groupHeight - 4
                    width: parent.width - x - 8
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    text: (group.row?.node?.description ?? "").replace(/\s*\n\s*/g, " ")
                    color: Shared.Config.textSecondary
                    font.pixelSize: Shared.Config.popupFontMini
                }
                DragSourceVeil {
                    visible: root.pane.dragVeil(group.row, !!group.row && root.pane.covered[group.row.id] === true)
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
                delegate: SlideCell {
                    id: cell
                    required property int index
                    objectName: "sheetCell"
                    pane: root.pane
                    at: line.entry.cells?.[index] ?? -1
                    highlightCovered: covered && root.pane.selectionCoverage[row?.id] === true
                    onScreen: root.onScreen
                    x: root.margin + index * (root.cellWidth + root.gap)
                    y: line.lead + root.gap / 2
                    width: root.cellWidth
                    height: line.height - line.lead - root.gap

                    Shared.Caption {
                        objectName: "sheetSlideNumber"
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        anchors.margins: 3
                        leftPadding: 4
                        rightPadding: 4
                        color: Shared.Config.textPrimary
                        font.pixelSize: Shared.Config.popupFontMini
                        text: Logic.slideNumber(cell.row, root.app.renderNumbering(cell.row?.doc))
                        Rectangle {
                            anchors.fill: parent
                            z: -1
                            color: Qt.alpha(Shared.Config.surface, 0.9)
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

    RowPointer {
        anchors.fill: list
        anchors.rightMargin: 10
        pane: root.pane
        keyboard: list
        // In the coordinates of the whole view, header included.
        itemOf: index => {
            const item = root.itemAt(index);
            return item?.dragHeader ?? item;
        }
        indexOf: (x, y) => root.indexAt(x, y + list.y)
        control: (row, x, y) => {
            if (root.onFold(row, x))
                root.app.toggle(row);
            else if (root.onEdit(row, x))
                root.app.describeBlock(row.doc, row.id);
            else
                return false;
            return true;
        }
        activate: (row, x, y) => {
            if (!row.group)
                return false;
            if (root.onDescription(indexOf(x, y), y + list.y))
                root.app.describeBlock(row.doc, row.id);
            else
                root.app.toggle(row);
            return true;
        }
        onWheel: wheel => root.wheel(wheel)
    }
}
