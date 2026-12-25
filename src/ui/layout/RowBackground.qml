import QtQuick
import ".." as Shared

Rectangle {
    property bool selected: false
    property bool highlighted: false
    property int stripe: -1

    radius: Shared.Config.controlRadius
    color: selected ? Shared.Config.accentSurface
        : highlighted ? Shared.Config.surfaceHover
        : stripe < 0 ? "transparent"
        : stripe % 2 === 0 ? Shared.Config.rowBase : Shared.Config.rowAlternate

    Behavior on color { ColorAnimation { duration: Shared.Config.feedbackDuration } }
}
