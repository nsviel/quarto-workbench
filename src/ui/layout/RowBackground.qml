import QtQuick
import ".." as Shared

Rectangle {
    property bool selected: false
    property bool highlighted: false
    property bool selectionHover: false
    property int stripe: -1
    property bool treeRow: false

    radius: Shared.Config.controlRadius
    color: selected ? (selectionHover && highlighted ? Shared.Config.accentHover : Shared.Config.accentSurface)
        : highlighted ? (treeRow ? Shared.Config.treeHover : Shared.Config.surfaceHover)
        : stripe < 0 ? "transparent"
        : stripe % 2 === 0 ? Shared.Config.rowBase : Shared.Config.rowAlternate

    Behavior on color { ColorAnimation { duration: Shared.Config.feedbackDuration } }
}
