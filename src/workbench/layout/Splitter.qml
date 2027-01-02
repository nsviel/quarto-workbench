import QtQuick
import "../../ui" as Shared

// Draggable separator between two panes. `moved` reports the pointer offset since the last event.
Rectangle {
    id: root
    property bool horizontal: false
    signal moved(real delta)
    signal released()

    implicitWidth: horizontal ? 0 : Shared.Config.splitterSize
    implicitHeight: horizontal ? Shared.Config.splitterSize : 0
    color: area.pressed ? Shared.Config.splitterPressed
        : area.containsMouse ? Shared.Config.splitterHover : "transparent"

    Rectangle {
        anchors.centerIn: parent
        width: root.horizontal ? parent.width : Shared.Config.borderWidth
        height: root.horizontal ? Shared.Config.borderWidth : parent.height
        color: Shared.Config.splitter
    }

    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        cursorShape: root.horizontal ? Qt.SplitVCursor : Qt.SplitHCursor
        property real origin: 0
        onPressed: mouse => origin = root.horizontal ? mouse.y : mouse.x
        onPositionChanged: mouse => {
            if (pressed)
                root.moved((root.horizontal ? mouse.y : mouse.x) - origin);
        }
        onReleased: root.released()
    }
}
