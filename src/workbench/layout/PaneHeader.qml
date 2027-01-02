import QtQuick
import "../../ui" as Shared

// Header of a collapsible pane: the shared panel header, whose title folds the pane.
Shared.PanelHeader {
    id: header

    property bool open: true
    signal toggled()

    glyph: open ? "󰅀" : "󰅂"
    implicitHeight: Shared.Config.tabHeight

    MouseArea {
        // Under the action buttons.
        z: -1
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: header.toggled()
    }
}
