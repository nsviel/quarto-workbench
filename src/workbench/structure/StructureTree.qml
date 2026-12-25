pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// One scrolling run of the rows of a StructurePane: all of them, or one presentation of the Overview
// under its header. The pane keeps the model, the selection, the drag and the rename.
Item {
    id: root

    required property var pane
    property int first: 0           // the first row of the pane shown here
    property int count: 0
    property int lifted: 0          // levels of the tree left out on the left
    property int head: -1           // the row shown as the header, if any
    property int thumbWidth: 128    // 0: titles alone
    property bool onScreen: true    // a column scrolled out of the board loads no picture
    readonly property var app: pane.app
    readonly property var headRow: pane.rows[head] ?? null
    readonly property alias view: list
    readonly property int headerHeight: head >= 0 ? 44 : 0

    function depthOf(row) {
        return Math.max(0, (row?.depth ?? 0) - lifted);
    }

    // Whether a row shows its slide. In Overview the headers of sections stay compact.
    function illustrates(row) {
        return thumbWidth > 0 && !!row?.slide && row.kind !== "document" && !(pane.columnar && row.kind === "section");
    }

    // The row of the pane at this height of the tree, or -1.
    function indexAt(y) {
        if (y < headerHeight)
            return y >= 0 ? head : -1;
        const index = list.indexAt(10, y - list.y + list.contentY);
        return index >= 0 && index < count ? first + index : -1;
    }

    // What a drop at this point aims at: a row and how far down it, or null. The room under the
    // last row is the end of the presentation.
    function aim(x, y, dragDoc) {
        const index = indexAt(y);
        if (index < 0) {
            if (y < headerHeight || y > height)
                return null;
            return {index: headRow ? head : pane.rows.findIndex(row => row.kind === "document" && row.doc === dragDoc),
                ratio: 0.5};
        }
        const item = itemAt(index);
        return item ? {index, ratio: mapToItem(item, 0, y).y / item.height} : null;
    }

    function itemAt(index) {
        return index === head ? header : list.itemAtIndex(index - first);
    }

    // The first and last rows of the pane on screen, null before the list is laid out.
    function visibleRange() {
        if (count <= 0 || list.height <= 0)
            return null;
        const at = y => list.indexAt(10, list.contentY + y);
        const top = at(1);
        const bottom = at(list.height - 1);
        return {first: first + Math.max(0, top), last: first + (bottom < 0 ? count - 1 : bottom)};
    }

    function show(index) {
        if (index >= first && index < first + count)
            list.positionViewAtIndex(index - first, ListView.Contain);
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

    // The list is not interactive, a drag moves rows: the wheel is applied here.
    function wheel(event) {
        if (!pane.scrollColumns(event))
            scrollBy(-(event.pixelDelta.y || event.angleDelta.y * 0.65));
    }

    Rectangle {
        id: header
        visible: root.head >= 0
        width: parent.width
        height: root.headerHeight
        readonly property bool selected: root.pane.isSelected(root.headRow)
        readonly property bool target: root.pane.dragging && root.pane.dropIndex === root.head
            && !root.pane.dropProblem
        color: selected ? Shared.Config.accentSurface
            : target ? Shared.Config.buttonHover
            : root.pane.hoverIndex === root.head ? Shared.Config.surfaceHover : Shared.Config.surfaceHeader

        readonly property bool active: !!root.headRow && root.headRow.doc === root.app.doc

        // The active presentation, whatever is selected in it.
        Rectangle {
            objectName: "activeColumn"
            visible: header.active
            width: parent.width
            height: 2
            color: Shared.Config.accent
        }
        Shared.Caption {
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.right: total.left
            anchors.rightMargin: 8
            y: 4
            text: (root.headRow?.local && root.headRow.expandable ? (root.headRow.open ? "▼ " : "▶ ") : "")
                + (root.headRow?.heading ?? "")
            font.bold: true
            color: header.active ? Shared.Config.accent : Shared.Config.textPrimary
        }
        Shared.Caption {
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 4
            objectName: "columnName"
            // What tells it from one titled alike; its path is in the tooltip.
            text: (root.headRow ? root.app.shortNames[root.headRow.doc] ?? "" : "")
                + (root.headRow?.summary ? " · " + root.headRow.summary : "")
            color: Shared.Config.textMuted
            font.pixelSize: Shared.Config.popupFontMini
        }
        Shared.Caption {
            id: total
            objectName: "columnCount"
            anchors.right: parent.right
            anchors.rightMargin: 10
            y: 4
            text: root.headRow?.slides === null || root.headRow?.slides === undefined ? ""
                : Logic.slidesText(root.headRow.slides, root.headRow.hiddenSlides)
            color: Shared.Config.textMuted
            font.pixelSize: Shared.Config.popupFontMini
        }

        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressed: mouse => {
                list.forceActiveFocus();
                // The triangle before the title of a summary opens it, without choosing it.
                if (mouse.button === Qt.LeftButton && root.headRow.local && root.headRow.expandable
                        && mouse.x < 26 && mouse.y < height / 2) {
                    root.app.toggle(root.headRow);
                    return;
                }
                if (!header.selected || mouse.button === Qt.LeftButton)
                    root.app.select(root.headRow, "single", root.pane.rows);
                if (mouse.button === Qt.RightButton)
                    root.pane.openMenu(this, mouse.x, mouse.y);
            }
            onPositionChanged: root.pane.hoverIndex = root.head
            onExited: root.pane.hoverIndex = -1
            onDoubleClicked: mouse => {
                if (mouse.button === Qt.LeftButton && root.headRow?.local && root.headRow.expandable && mouse.x >= 26)
                    root.app.toggle(root.headRow);
            }
            onWheel: wheel => wheel.accepted = root.pane.scrollColumns(wheel)

            Shared.StatusTooltip {
                visible: parent.containsMouse && !root.pane.dragging
                text: root.headRow ? root.app.documentPath(root.headRow.doc) : ""
            }
        }
    }

    ListView {
        id: list
        anchors.fill: parent
        anchors.topMargin: root.headerHeight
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
            readonly property int at: root.first + index     // in the rows of the pane
            readonly property var row: root.pane.rows[at] ?? null
            readonly property int depth: root.depthOf(row)
            readonly property bool illustrated: root.illustrates(row)
            readonly property var allImages: illustrated
                ? root.pane.backend.thumbs[row.doc]?.[row.slide.hash] ?? [] : []
            // A part shows its own slide.
            readonly property var images: row?.kind === "part" ? allImages.slice(row.part, row.part + 1)
                : allImages
            readonly property bool selected: root.pane.isSelected(row)
            // A closed row of a summary holding what is selected.
            readonly property bool holding: !selected && root.pane.planning && !!row?.local && !row.open
                && row.doc === root.app.doc && (row.kind === "run" ? row.ids.some(id => root.app.selection.includes(id))
                    : !!row.node && root.app.selection.some(id => Logic.find(row.node, id)))
            // Carried along by a selected section or block.
            readonly property bool covered: !selected && !!row && row.doc === root.app.doc
                && root.pane.covered[row.id] === true
            readonly property bool cut: !!row && row.doc === root.app.clipboard?.doc
                && (row.kind === "run" ? row.ids.every(id => root.app.cutIds.includes(id))
                    : root.app.cutIds.includes(row.id))
            // A block of the Blocks mode: an area of its colour holding its title and description.
            readonly property bool card: root.pane.planning && row?.kind === "block"
            readonly property color tint: root.pane.planning && row?.tint !== undefined
                ? root.pane.tints[row.tint % root.pane.tints.length] : "transparent"
            readonly property int titleHeight: card ? 26 : height
            readonly property bool target: root.pane.dragging && root.pane.dropIndex === at
                && !root.pane.dropProblem
            readonly property bool insertion: root.pane.dragging && root.pane.lineIndex === at
                && !root.pane.dropProblem
            width: list.width
            height: card ? 26 + about.implicitHeight + 14
                : illustrated ? Math.round(root.thumbWidth * 9 / 16) + 6 : 26

            Rectangle {
                objectName: "blockArea"
                visible: line.tint.a > 0
                x: line.card ? 2 + line.depth * root.pane.indent : 2
                y: line.card ? 3 : 0
                width: line.width - x - 4
                height: line.height - y
                color: Qt.alpha(line.tint, line.card ? 0.14 : 0.05)
                Rectangle {
                    width: 3
                    height: parent.height
                    color: line.tint
                    opacity: line.card ? 1 : 0.5
                }
            }

            Rectangle {
                anchors.fill: parent
                color: line.selected ? Shared.Config.accentSurface
                    : line.target && root.pane.dropWhere === "inside" ? Shared.Config.buttonHover
                    : line.covered || line.holding ? Shared.Config.surfaceHover
                    : root.pane.hoverIndex === line.at ? Shared.Config.surfaceHover : "transparent"
                opacity: line.card ? 0.55 : 1
            }

            // Connection lines of the Unix tree command.
            Repeater {
                model: Math.max(0, line.depth - 1)
                delegate: Rectangle {
                    required property int index
                    visible: line.row?.guides[index + root.lifted] === true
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
                height: line.row?.last ? line.titleHeight / 2 : line.height
                color: root.pane.guide
            }
            Rectangle {
                visible: line.depth > 0
                x: 10 + (line.depth - 1) * root.pane.indent
                y: Math.round(line.titleHeight / 2)
                width: root.pane.indent - 8
                height: 1
                color: root.pane.guide
            }

            Shared.Caption {
                id: fold
                x: 4 + line.depth * root.pane.indent
                width: 14
                height: line.titleHeight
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
                height: line.titleHeight
                width: Math.max(0, Math.min(implicitWidth,
                    line.width - x - (line.illustrated ? root.thumbWidth + 34 : 8)
                        - (total.visible ? total.implicitWidth + 24 : 0)))
                text: line.row?.title ?? ""
                color: ["block", "cover"].includes(line.row?.kind) ? Shared.Config.structureBlock
                    : line.row?.untitled || line.row?.kind === "part" ? Shared.Config.textSecondary : Shared.Config.textPrimary
                font.bold: ["course", "document", "block", "cover", "section"].includes(line.row?.kind)
                font.italic: line.row?.untitled === true || line.row?.kind === "title"
                    || line.row?.node?.hidden === true
                opacity: line.cut ? 0.45 : 1
            }

            Shared.Caption {
                id: total
                objectName: "rowCount"
                visible: text !== ""
                anchors.right: line.illustrated ? preview.left : parent.right
                anchors.rightMargin: 12
                height: line.titleHeight
                text: Logic.rowCount(line.row)
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
            }

            Shared.Caption {
                id: about
                objectName: "blockDescription"
                visible: line.card
                x: name.x
                y: 28
                width: Math.max(0, line.width - x - 14)
                text: !line.card ? "" : line.row.node.description || "Double-click to describe"
                wrapMode: Text.Wrap
                maximumLineCount: 6
                color: line.card && line.row.node.description ? Shared.Config.textSecondary : Shared.Config.textMuted
                font.italic: line.card && !line.row.node.description
            }

            // The line joining a title to its thumbnail.
            Rectangle {
                visible: line.illustrated
                anchors.left: name.right
                anchors.leftMargin: 8
                anchors.right: total.visible ? total.left : preview.left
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

            Rectangle {
                objectName: "insertionLine"
                visible: line.insertion
                x: 4 + Math.max(0, root.pane.lineDepth - root.lifted) * root.pane.indent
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
            return root.pane.renamable(row) && x >= left && x <= left + metrics.advanceWidth(row.title);
        }

        Timer {
            id: rename
            interval: Qt.styleHints.mouseDoubleClickInterval
            onTriggered: root.pane.editName()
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

        // Whether this point is on the description of a block, under its title.
        function onDescription(y) {
            const item = root.itemAt(indexAt(y));
            return !!item?.card && mapToItem(item, 0, y).y > item.titleHeight;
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
                onName = root.app.selection.length === 1 && overName(row, mouse.x) && !onDescription(mouse.y);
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
                root.pane.startDrag(pressedRow);
            }
            root.pane.dragTo(mapToItem(root.pane, mouse.x, mouse.y), !!(mouse.modifiers & Qt.ControlModifier));
        }
        onReleased: mouse => {
            if (root.pane.dragging)
                root.pane.drop(!!(mouse.modifiers & Qt.ControlModifier));
            else if (deferred && pressedRow) {
                root.app.select(pressedRow, toggling ? "toggle" : "single", root.pane.rows);
                if (onName && root.pane.columnar)
                    rename.restart();       // unless this click is the first of two
                else if (onName)
                    root.pane.editName();
            }
            pressedRow = null;
        }
        onCanceled: root.pane.cancelDrag()
        onExited: root.pane.hoverIndex = -1
        onWheel: wheel => root.wheel(wheel)
        onDoubleClicked: mouse => {
            const row = rowAt(mouse.y);
            // In the tree a double click on a name is left to the renaming its first click began; in
            // Overview it opens the slide, and that renaming is called off.
            if (mouse.button !== Qt.LeftButton || !row || onFold(row, mouse.x)
                    || !root.pane.columnar && overName(row, mouse.x))
                return;
            rename.stop();
            deferred = false;
            if (onDescription(mouse.y)) {
                root.app.describeBlock(row.doc, row.id);
                return;
            }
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
        readonly property int local: root.pane.renamingIndex - root.first
        readonly property Item line: local >= 0 && local < root.count && list.contentHeight > 0
            ? list.itemAtIndex(local) : null
        visible: line !== null
        x: 4 + root.depthOf(row) * root.pane.indent + 17 - leftPadding
        y: line ? list.y + line.y - list.contentY + (line.titleHeight - height) / 2 : 0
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
