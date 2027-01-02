import QtQuick
import "../../ui" as Shared

// Two panes stacked in a column, each folding to its header, either taking the whole column for a
// while. The panes are only placed here: none of them is ever created again.
Item {
    id: root

    required property Item upper
    required property Item lower
    required property string name        // of its splitter
    property real upperHeader: 0
    property real lowerHeader: 0
    property bool upperOpen: true
    property bool lowerOpen: true
    property string maximized: ""        // "upper", "lower" or ""
    property real share: 0               // of the column for the lower pane; 0: `preferred`
    property real preferred: height / 2
    property int minimum: 120
    signal shareChosen(real share)
    property bool contextEnabled: false
    signal contextRequested(Item anchor, point position)

    readonly property bool split: !maximized && upperOpen && lowerOpen
    readonly property real gap: maximized ? 0 : split ? divider.implicitHeight : rule.implicitHeight
    // The lower pane unfolded beside the upper one.
    readonly property real unfolded: Math.round(Math.max(minimum, Math.min(height - gap - minimum,
        share > 0 ? height * share : preferred)))
    readonly property real lowerHeight: maximized === "lower" ? height : maximized ? 0
        : !lowerOpen ? lowerHeader : !upperOpen ? Math.max(0, height - gap - upperHeader) : unfolded
    readonly property real upperHeight: maximized === "upper" ? height : maximized ? 0
        : !upperOpen ? upperHeader : Math.max(0, height - gap - lowerHeight)

    Binding {
        root.upper.width: root.width
        root.upper.height: root.upperHeight
        root.upper.visible: root.maximized !== "lower"
    }
    Binding {
        root.lower.y: root.maximized ? 0 : root.upperHeight + root.gap
        root.lower.width: root.width
        root.lower.height: root.lowerHeight
        root.lower.visible: root.maximized !== "upper"
    }

    // Over the margins the panes fill around themselves.
    Splitter {
        id: divider
        objectName: root.name
        z: 1
        visible: root.split
        horizontal: true
        y: root.upperHeight
        width: root.width
        height: implicitHeight
        onMoved: delta => root.shareChosen(Math.max(root.minimum, Math.min(root.height - root.gap - root.minimum,
            root.lowerHeight - delta)) / root.height)
    }
    // Keep the folded editor reachable through the separator as well.
    Item {
        id: contextHandle
        z: 2
        y: root.upperHeight + (root.gap - height) / 2
        width: root.width
        height: divider.implicitHeight
        visible: root.contextEnabled && !root.maximized
        TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: point => root.contextRequested(contextHandle, point.position)
        }
    }

    Shared.Separator {
        id: rule
        objectName: root.contextEnabled ? root.name + "Rule" : ""
        z: 1
        visible: !root.split && !root.maximized
        y: root.upperHeight
        width: root.width
    }
}
