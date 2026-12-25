pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared
import "../Logic.js" as Logic

// The header of the column of a presentation in Overview. It stands for the document.
Rectangle {
    id: header

    required property var pane
    required property int head          // the row of the pane this column is for, -1 for none
    required property Item keyboard     // what takes the keys once the header is pressed
    readonly property var app: pane.app
    readonly property var headRow: pane.rows[head] ?? null

    visible: head >= 0
    height: head >= 0 ? 44 : 0
    readonly property bool selected: header.pane.isSelected(header.headRow)
    readonly property bool target: header.pane.dragging && header.pane.dropIndex === header.head
        && !header.pane.dropProblem
    // In the Structure mode, what is selected or pointed at is a rounded area of the header.
    readonly property bool rounded: header.pane.mode === "structure"
    readonly property color state: selected ? Shared.Config.accentSurface
        : target ? Shared.Config.buttonHover
        : header.pane.hoverIndex === header.head ? Shared.Config.surfaceHover : Shared.Config.surfaceHeader
    color: rounded ? Shared.Config.surfaceHeader : state

    Rectangle {
        visible: header.rounded
        anchors.fill: parent
        anchors.margins: 2
        radius: Shared.Config.secondaryTabRadius
        color: header.state
    }

    readonly property bool active: !!header.headRow && header.headRow.doc === header.app.doc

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
        text: (header.headRow?.local && header.headRow.expandable ? (header.headRow.open ? "▼ " : "▶ ") : "")
            + (header.headRow?.heading ?? "")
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
        text: (header.headRow ? header.app.shortNames[header.headRow.doc] ?? "" : "")
            + (header.headRow?.summary ? " · " + header.headRow.summary : "")
        color: Shared.Config.textMuted
        font.pixelSize: Shared.Config.popupFontMini
    }
    Shared.Caption {
        id: total
        objectName: "columnCount"
        anchors.right: parent.right
        anchors.rightMargin: 10
        y: 4
        text: header.headRow?.slides === null || header.headRow?.slides === undefined ? ""
            : Logic.slidesText(header.headRow.slides, header.headRow.hiddenSlides)
        color: Shared.Config.textMuted
        font.pixelSize: Shared.Config.popupFontMini
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onPressed: mouse => {
            header.keyboard.forceActiveFocus();
            // The triangle before the title of a summary opens it, without choosing it.
            if (mouse.button === Qt.LeftButton && header.headRow.local && header.headRow.expandable
                    && mouse.x < 26 && mouse.y < height / 2) {
                header.app.toggle(header.headRow);
                return;
            }
            if (!header.selected || mouse.button === Qt.LeftButton)
                header.app.select(header.headRow, "single", header.pane.rows);
            if (mouse.button === Qt.RightButton)
                header.pane.openMenu(this, mouse.x, mouse.y);
        }
        onPositionChanged: header.pane.hoverIndex = header.head
        onExited: header.pane.hoverIndex = -1
        onDoubleClicked: mouse => {
            if (mouse.button === Qt.LeftButton && header.headRow?.local && header.headRow.expandable && mouse.x >= 26)
                header.app.toggle(header.headRow);
        }
        onWheel: wheel => wheel.accepted = header.pane.scrollColumns(wheel)

        Shared.StatusTooltip {
            visible: parent.containsMouse && !header.pane.dragging
            text: header.headRow ? header.app.documentPath(header.headRow.doc) : ""
        }
    }
}
