import QtQuick
import "../core/ui" as Shared

// Header of a collapsible pane: the shared panel header, whose title folds the pane.
Shared.PanelHeader {
    id: header

    property bool open: true
    property real above: 0      // margin of the panel over the header, filled with it
    signal toggled()

    glyph: open ? "󰅀" : "󰅂"
    implicitHeight: Shared.Config.tabHeight

    Rectangle {
        z: -2
        anchors.fill: parent
        anchors.margins: -Shared.Config.compactSpacing
        anchors.topMargin: -header.above
        anchors.bottomMargin: 0
        color: Shared.Config.surfaceHeader
    }

    MouseArea {
        // Under the action buttons.
        z: -1
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: header.toggled()
    }
}
