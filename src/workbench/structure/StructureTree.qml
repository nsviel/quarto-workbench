pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The tree of Editor mode: the rows of a StructurePane in one scrolling run. The pane keeps the
// model, the selection, the drag and the rename.
Item {
    id: root

    required property var pane
    property int count: 0
    property int thumbWidth: 128    // 0: titles alone
    // What the pane asks of any of its views; this one holds every row and has no header.
    readonly property int first: 0
    readonly property int head: -1
    readonly property bool onScreen: true
    readonly property int headerHeight: 0
    readonly property var app: pane.app
    readonly property alias view: list

    function depthOf(row) {
        return row?.depth ?? 0;
    }

    // Whether a row shows its slide.
    function illustrates(row) {
        return thumbWidth > 0 && !!row?.slide && row.kind !== "document";
    }

    // What a row writes as its title. The structure shows authored titles alone; the label made up
    // for the others stays what the row is known by.
    function shownTitle(row) {
        return ["slide", "section"].includes(row?.kind) && row.node ? Logic.authored(row.node)
            : row?.title ?? "";
    }

    // The row of the pane at this height of the tree, or -1.
    function indexAt(y) {
        const index = y < 0 ? -1 : list.indexAt(10, y + list.contentY);
        return index >= 0 && index < count ? index : -1;
    }

    // What a drop at this point aims at: a row and how far down it, or null. The room under the
    // last row is the end of the presentation.
    function aim(x, y, dragDoc) {
        const index = indexAt(y);
        if (index < 0) {
            if (y < 0 || y > height)
                return null;
            return {index: pane.rows.findIndex(row => row.kind === "document" && row.doc === dragDoc), ratio: 0.5};
        }
        const item = itemAt(index);
        return item ? {index, ratio: mapToItem(item, 0, y).y / item.height} : null;
    }

    function itemAt(index) {
        return list.itemAtIndex(index);
    }

    // The first and last rows of the pane on screen, null before the list is laid out.
    function visibleRange() {
        if (count <= 0 || list.height <= 0)
            return null;
        const at = y => list.indexAt(10, list.contentY + y);
        const top = at(1);
        const bottom = at(list.height - 1);
        return {first: Math.max(0, top), last: bottom < 0 ? count - 1 : bottom};
    }

    function show(index) {
        if (index >= 0 && index < count)
            list.positionViewAtIndex(index, ListView.Contain);
    }

    // Kept across a rebuild of the rows.
    function position() {
        return list.contentY - list.originY;
    }
    function restore(y) {
        list.forceLayout();
        list.contentY = list.originY + Math.max(0, Math.min(y, list.contentHeight - list.height));
    }

    function scrollBy(step) {
        const before = list.contentY;
        list.contentY = Math.max(list.originY,
            Math.min(list.originY + Math.max(0, list.contentHeight - list.height), list.contentY + step));
        return list.contentY !== before;
    }

    // While dragging near an edge.
    function edgeScroll(x, y) {
        const step = y < 40 ? -14 : y > list.height - 40 ? 14 : 0;
        return step ? scrollBy(step) : false;
    }

    // The list is not interactive, a drag moves rows: the wheel is applied here.
    function wheel(event) {
        scrollBy(-(event.pixelDelta.y || event.angleDelta.y * 0.65));
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: root.count
        boundsBehavior: Flickable.StopAtBounds
        interactive: false
        reuseItems: false
        cacheBuffer: 600
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        onContentYChanged: root.app.prioritize()
        onHeightChanged: root.app.prioritize()
        Keys.onPressed: event => root.pane.handleKey(event)
        Keys.onReleased: event => {
            if (event.key === Qt.Key_Control && root.pane.dragging)
                root.pane.setCopy(false);
        }

        delegate: Item {
            id: line
            required property int index
            readonly property int at: index                  // in the rows of the pane
            readonly property var row: root.pane.rows[at] ?? null
            readonly property int depth: root.depthOf(row)
            readonly property bool illustrated: root.illustrates(row)
            readonly property var allImages: illustrated
                ? root.pane.backend.thumbs[row.doc]?.[row.slide.hash] ?? [] : []
            // A part shows its own slide.
            readonly property var images: row?.kind === "part" ? allImages.slice(row.part, row.part + 1)
                : allImages
            readonly property bool selected: root.pane.isSelected(row)
            // Carried along by a selected section or block.
            readonly property bool covered: !selected && !!row && row.doc === root.app.doc
                && root.pane.covered[row.id] === true
            readonly property bool cut: !!row && row.doc === root.app.clipboard?.doc
                && root.app.cutIds.includes(row.id)
            readonly property bool target: root.pane.dragging && root.pane.dropIndex === at
                && !root.pane.dropProblem
            readonly property bool insertion: root.pane.dragging && root.pane.lineIndex === at
                && !root.pane.dropProblem
            width: list.width
            height: illustrated ? Math.round(root.thumbWidth * 9 / 16) + 6 : 26

            // The open blocks around a row of the structure, each a lighter area from its header to
            // its last row shown.
            Repeater {
                model: line.row?.areas?.length ?? 0
                delegate: Rectangle {
                    required property int index
                    readonly property var area: line.row?.areas?.[index] ?? ({depth: 0})
                    readonly property int round: Shared.Config.secondaryTabRadius
                    objectName: "groupArea"
                    x: 2 + area.depth * root.pane.indent
                    y: area.top ? 1 : 0
                    width: line.width - x - 4
                    height: line.height - y - (area.bottom ? 1 : 0)
                    color: Shared.Config.surfaceStructureBlock
                    topLeftRadius: area.top ? round : 0
                    topRightRadius: area.top ? round : 0
                    bottomLeftRadius: area.bottom ? round : 0
                    bottomRightRadius: area.bottom ? round : 0
                }
            }

            // What is selected or pointed at: a rounded area from the row's indentation.
            Rectangle {
                objectName: "rowHighlight"
                x: 2 + line.depth * root.pane.indent
                y: 1
                width: line.width - x - 4
                height: line.height - 2 * y
                radius: Shared.Config.secondaryTabRadius
                color: line.selected ? Shared.Config.treeSelection
                    : line.target && root.pane.dropWhere === "inside" ? Shared.Config.dropTargetSurface
                    : line.covered ? Shared.Config.surfaceHover
                    : root.pane.hoverIndex === line.at ? Shared.Config.treeHover : "transparent"
            }

            // Connection lines of the Unix tree command.
            Repeater {
                model: Math.max(0, line.depth - 1)
                delegate: Rectangle {
                    required property int index
                    visible: line.row?.guides[index] === true
                    x: 10 + index * root.pane.indent
                    width: 1
                    height: line.height
                    color: root.pane.guide
                }
            }
            Rectangle {
                visible: line.depth > 0
                x: 10 + (line.depth - 1) * root.pane.indent
                width: 1
                height: line.row?.last ? line.height / 2 : line.height
                color: root.pane.guide
            }
            Rectangle {
                visible: line.depth > 0
                x: 10 + (line.depth - 1) * root.pane.indent
                y: Math.round(line.height / 2)
                width: root.pane.indent - 8
                height: 1
                color: root.pane.guide
            }

            Shared.Caption {
                id: fold
                x: 4 + line.depth * root.pane.indent
                width: 14
                height: line.height
                text: line.row?.expandable ? (line.row.open ? "▼" : "▶") : ""
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
                horizontalAlignment: Text.AlignHCenter
            }

            Shared.Caption {
                id: name
                objectName: "rowLabel"
                visible: root.pane.renamingIndex !== line.at
                anchors.left: fold.right
                anchors.leftMargin: 3
                height: line.height
                width: Math.max(0, Math.min(implicitWidth,
                    line.width - x - (line.illustrated ? root.thumbWidth + 34
                        : 8 + (number.text !== "" ? number.implicitWidth + 8 : 0))))
                text: root.shownTitle(line.row)
                color: ["block", "cover"].includes(line.row?.kind) ? Shared.Config.structureBlock
                    : line.row?.untitled || line.row?.kind === "part" ? Shared.Config.textSecondary : Shared.Config.textPrimary
                font.bold: ["course", "document", "block", "cover", "section"].includes(line.row?.kind)
                font.italic: line.row?.untitled === true || line.row?.kind === "title"
                    || line.row?.node?.hidden === true
                opacity: line.cut ? 0.45 : 1
            }

            // The place of the slide in the source: under the title, in its place without one, beside it
            // where the row has a single line.
            Shared.Caption {
                id: number
                objectName: "rowNumber"
                visible: text !== ""
                    && root.pane.renamingIndex !== line.at
                x: !line.illustrated && name.text !== "" ? name.x + name.width + 8 : name.x
                y: line.illustrated && name.text !== "" ? Math.round(line.height / 2) + 9
                    : Math.round((line.height - height) / 2)
                text: line.row?.kind === "block"
                    ? Logic.blockCount(line.row.node, root.app.renderNumbering(line.row.doc))
                    : Logic.slideNumber(line.row, root.app.renderNumbering(line.row?.doc))
                color: Shared.Config.textMuted
                font.family: Shared.Config.codeFontFamily
                font.pixelSize: Shared.Config.popupFontMini
                opacity: line.cut ? Shared.Config.disabledOpacity : 1
            }

            // The line joining a title to its thumbnail; an open block does without.
            Rectangle {
                objectName: "rowJoin"
                visible: line.illustrated && !line.row?.areas
                anchors.left: name.text !== "" ? name.right : number.right
                anchors.leftMargin: 8
                anchors.right: preview.left
                anchors.rightMargin: 4
                y: Math.round(line.height / 2)
                height: 1
                color: line.selected ? Shared.Config.accent : root.pane.guide
            }

            Rectangle {
                id: preview
                visible: line.illustrated
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                width: root.thumbWidth
                height: Math.round(width * 9 / 16)
                color: Shared.Config.surfaceRaised
                border.width: line.selected ? 2 : 1
                border.color: line.selected ? Shared.Config.accent : Shared.Config.border
                opacity: line.row?.node?.hidden ? 0.4 : 1

                Image {
                    objectName: "thumbnail"
                    anchors.fill: parent
                    anchors.margins: parent.border.width
                    source: root.onScreen && line.images.length ? "file://" + line.images[0] : ""
                    asynchronous: true
                    fillMode: Image.PreserveAspectFit
                    sourceSize.width: 480
                }
                Shared.Caption {
                    anchors.centerIn: parent
                    visible: !line.images.length
                    text: "…"
                    color: Shared.Config.textMuted
                }
                Rectangle {
                    visible: line.images.length > 1
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    width: count.implicitWidth + 6
                    height: count.implicitHeight
                    color: Shared.Config.surface
                    Shared.Caption {
                        id: count
                        x: 3
                        text: "×" + line.images.length
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                }
            }

            DragSourceVeil {
                visible: root.pane.dragVeil(line.row, line.covered)
            }

            Rectangle {
                objectName: "insertionLine"
                visible: line.insertion
                x: 4 + root.pane.lineDepth * root.pane.indent
                width: parent.width - x - 8
                y: root.pane.lineBelow ? parent.height - height : 0
                height: 2
                color: Shared.Config.accent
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
        property bool toggling: false       // Ctrl on a selected row: taken out on release, not dragged
        property bool onName: false

        function indexAt(y) {
            return root.indexAt(y + list.y);
        }

        function rowAt(y) {
            return root.pane.rows[indexAt(y)] ?? null;
        }

        function onFold(row, x) {
            const left = 4 + root.depthOf(row) * root.pane.indent;
            return row.expandable && x >= left - 4 && x <= left + 18;
        }

        function overName(row, x) {
            const left = 4 + root.depthOf(row) * root.pane.indent + 17;
            metrics.font.bold = ["block", "section"].includes(row.kind);
            // Without a title, its number stands where one would be clicked.
            const shown = root.shownTitle(row);
            return root.pane.renamable(row) && x >= left
                && x <= left + (shown ? metrics.advanceWidth(shown) : 24);
        }

        FontMetrics {
            id: metrics
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontSecondary
        }

        cursorShape: !root.pane.dragging ? Qt.ArrowCursor : root.pane.dropProblem ? Qt.ForbiddenCursor
            : root.pane.dragCopy ? Qt.DragCopyCursor : Qt.ClosedHandCursor

        // Given up, from the keyboard or because the text changed: the button still held does nothing.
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
            onName = false;
            const row = rowAt(mouse.y);
            pressedRow = row;
            if (!row || row.kind === "course")
                return;
            const selected = root.pane.isSelected(row);
            if (mouse.button === Qt.RightButton) {
                if (!selected)
                    root.app.select(row, "single", root.pane.rows);
                root.pane.openMenu(mouseArea, mouse.x, mouse.y);
            } else if (onFold(row, mouse.x)) {
                root.app.toggle(row);
                pressedRow = null;
            } else if (mouse.modifiers & Qt.ControlModifier) {
                if (selected)
                    deferred = toggling = true;
                else
                    root.app.select(row, "toggle", root.pane.rows);
            } else if (mouse.modifiers & Qt.ShiftModifier) {
                root.app.select(row, "range", root.pane.rows);
            } else if (selected) {
                // Pressing inside a selection may start dragging all of it.
                deferred = true;
                // A click on the name of the only selected row renames it.
                onName = root.app.selection.length === 1 && overName(row, mouse.x);
            } else {
                root.app.select(row, "single", root.pane.rows);
            }
        }
        onPositionChanged: mouse => {
            root.pane.hoverIndex = indexAt(mouse.y);
            if (!(pressedButtons & Qt.LeftButton) || !pressedRow)
                return;
            if (!root.pane.dragging) {
                if (Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) < 10
                        || ["course", "document", "cover", "title"].includes(pressedRow.kind)
                        || !root.pane.isSelected(pressedRow))
                    return;
                const item = root.itemAt(indexAt(origin.y));
                root.pane.startDrag(pressedRow, item?.row === pressedRow ? item : null);
            }
            root.pane.dragTo(mapToItem(root.pane, mouse.x, mouse.y), !!(mouse.modifiers & Qt.ControlModifier));
        }
        onReleased: mouse => {
            if (root.pane.dragging)
                root.pane.drop(!!(mouse.modifiers & Qt.ControlModifier));
            else if (deferred && pressedRow) {
                root.app.select(pressedRow, toggling ? "toggle" : "single", root.pane.rows);
                if (onName)
                    root.pane.editName();
            }
            pressedRow = null;
        }
        onCanceled: root.pane.cancelDrag()
        onExited: root.pane.hoverIndex = -1
        onWheel: wheel => root.wheel(wheel)
        onDoubleClicked: mouse => {
            const row = rowAt(mouse.y);
            // A double click on a name is left to the renaming its first click began.
            if (mouse.button !== Qt.LeftButton || !row || onFold(row, mouse.x) || overName(row, mouse.x))
                return;
            deferred = false;
            // A slide is opened by its arrow: a double click on it goes to its source, as on any slide.
            if (row.expandable && row.kind !== "slide")
                root.app.toggle(row);
            else
                root.app.focusEditor();
        }
    }

    // Over the area of the list, which would otherwise take its clicks.
    Shared.NameField {
        id: nameField
        objectName: "rowName"
        readonly property var row: root.pane.rows[root.pane.renamingIndex] ?? null
        readonly property int local: root.pane.renamingIndex
        readonly property Item line: local >= 0 && local < root.count && list.contentHeight > 0
            ? list.itemAtIndex(local) : null
        visible: line !== null
        x: 4 + root.depthOf(row) * root.pane.indent + 17 - leftPadding
        y: line ? line.y - list.contentY + (line.height - height) / 2 : 0
        width: list.width - x - (root.illustrates(row) ? root.thumbWidth + 20 : 8)
        subject: line && root.pane.renaming ? root.app.nameSubject(root.pane.renaming.doc, root.pane.renaming.id) : null
        onRenamed: (subject, value) => root.app.renameNode(subject, value)
        onEditedChanged: if (!edited) root.pane.renaming = null
        onDone: list.forceActiveFocus()

        Connections {
            target: root.pane
            function onNameRequested() {
                if (nameField.line)
                    Qt.callLater(() => nameField.forceActiveFocus());
            }
        }
    }
}
