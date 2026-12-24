import QtQuick
import "../core/ui" as Shared

// The colour picker over the window, beside the square it was opened from.
MouseArea {
    id: root

    property var done: null
    property point at: Qt.point(0, 0)
    readonly property alias picker: picker
    property Item focusBefore: null

    visible: false
    // Keeps the pointer from the panes behind, which would take the keyboard.
    hoverEnabled: true
    onClicked: finish(false, "")
    onWheel: wheel => wheel.accepted = true

    function ask(value, callback, point) {
        focusBefore = root.Window.activeFocusItem;
        done = callback;
        at = mapFromItem(null, point.x, point.y);
        visible = true;
        picker.open(value);
    }

    function finish(accepted, value) {
        const callback = done;
        done = null;
        visible = false;
        focusBefore?.forceActiveFocus();
        if (accepted && callback)
            callback(value);
    }

    Shared.ColorPicker {
        id: picker
        objectName: "colorPicker"
        x: Math.max(8, Math.min(root.at.x, root.width - width - 8))
        // Under the square, over it when there is no room.
        y: root.at.y + 16 + height <= root.height - 8 ? root.at.y + 16 : Math.max(8, root.at.y - height - 6)
        onAccepted: value => root.finish(true, value)
        onCanceled: root.finish(false, "")
    }
}
