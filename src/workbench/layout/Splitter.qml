import QtQuick
import "../../ui" as Shared

// Draggable separator between two panes. `moved` reports the pointer offset since the last event.
Rectangle {
    id: root
    property bool horizontal: false
    signal moved(real delta)
    signal released()

    // Organide reveals a fixed-width panel through a clipped viewport. The handle
    // and the space reserved beside it follow the same progress.
    property bool animatePanel: false
    property bool panelOpen: true
    property real panelWidth: 0
    property real panelProgress: panelOpen ? 1 : 0
    readonly property bool panelMoving: panelProgress !== (panelOpen ? 1 : 0)
    readonly property real revealedWidth: Math.round(panelWidth * panelProgress)
    readonly property real extent: revealedWidth + width

    Behavior on panelProgress {
        enabled: root.animatePanel
        NumberAnimation {
            duration: root.panelOpen ? 400 : 350
            easing.type: Shared.Config.spatialEasing
        }
    }

    width: Math.round(implicitWidth * panelProgress)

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
        enabled: !root.panelMoving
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
