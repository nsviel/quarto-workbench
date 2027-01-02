import QtQuick

// The pointer over the thumbnails of Overview, in Contact Sheet as in Timeline: it selects, opens
// the menu, starts and drops a drag. The view says what lies under a point.
MouseArea {
    id: root

    required property var pane
    required property Item keyboard     // what takes the keys once something is pressed
    readonly property var app: pane.app
    property var itemOf: index => null
    property var indexOf: (x, y) => -1
    // What of a row acts by itself, such as the triangle of a block: true when it has.
    property var control: (row, x, y) => false
    // A double click on a row: true when the view has dealt with it.
    property var activate: (row, x, y) => false

    function rowAt(x, y) {
        return pane.rows[indexOf(x, y)] ?? null;
    }

    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    preventStealing: true
    property point origin: Qt.point(0, 0)
    property var pressedRow: null
    property bool deferred: false
    property bool toggling: false       // Ctrl on a selected slide: taken out on release, not dragged
    property bool used: false           // the press was taken by a control of the row

    cursorShape: !pane.dragging ? Qt.ArrowCursor : pane.dropProblem ? Qt.ForbiddenCursor
        : pane.dragCopy ? Qt.DragCopyCursor : Qt.ClosedHandCursor

    Connections {
        target: root.pane
        function onDragCancelled() {
            root.pressedRow = null;
            root.deferred = false;
        }
    }

    onPressed: mouse => {
        keyboard.forceActiveFocus();
        origin = Qt.point(mouse.x, mouse.y);
        deferred = false;
        toggling = false;
        used = false;
        const row = rowAt(mouse.x, mouse.y);
        pressedRow = row;
        if (!row)
            return;
        if (mouse.button === Qt.LeftButton && control(row, mouse.x, mouse.y)) {
            used = true;
            pressedRow = null;
            return;
        }
        const selected = pane.isSelected(row);
        if (mouse.button === Qt.RightButton) {
            if (!selected)
                app.select(row, "single", pane.rows);
            pane.openMenu(root, mouse.x, mouse.y);
        } else if (mouse.modifiers & Qt.ControlModifier) {
            if (selected)
                deferred = toggling = true;
            else
                app.select(row, "toggle", pane.rows);
        } else if (mouse.modifiers & Qt.ShiftModifier) {
            app.select(row, "range", pane.rows);
        } else if (selected) {
            deferred = true;        // pressing inside a selection may start dragging all of it
        } else {
            app.select(row, "single", pane.rows);
        }
    }
    onPositionChanged: mouse => {
        pane.hoverIndex = indexOf(mouse.x, mouse.y);
        if (!(pressedButtons & Qt.LeftButton) || !pressedRow)
            return;
        if (!pane.dragging) {
            if (Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) < 10
                    || ["document", "title"].includes(pressedRow.kind) || !pane.isSelected(pressedRow))
                return;
            const item = itemOf(indexOf(origin.x, origin.y));
            pane.startDrag(pressedRow, item?.row === pressedRow ? item : null);
        }
        pane.dragTo(mapToItem(pane, mouse.x, mouse.y), !!(mouse.modifiers & Qt.ControlModifier));
    }
    onReleased: mouse => {
        if (pane.dragging)
            pane.drop(!!(mouse.modifiers & Qt.ControlModifier));
        else if (deferred && pressedRow)
            app.select(pressedRow, toggling ? "toggle" : "single", pane.rows);
        pressedRow = null;
    }
    onCanceled: pane.cancelDrag()
    onExited: pane.hoverIndex = -1
    onDoubleClicked: mouse => {
        const row = rowAt(mouse.x, mouse.y);
        if (mouse.button !== Qt.LeftButton || !row || used)
            return;
        deferred = false;
        if (!activate(row, mouse.x, mouse.y) && row.kind !== "document")
            app.focusEditor();
    }
}
