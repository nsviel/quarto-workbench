import QtQuick
import ".." as Shared

Rectangle {
    id: gauge
    property real fraction: 0
    property color accent: Shared.Config.accent
    property int animationDuration: Shared.Config.progressDuration
    implicitHeight: Shared.Config.trackHeight
    height: implicitHeight
    radius: height / 2
    color: Shared.Config.surfaceControl
    clip: true

    Rectangle {
        width: gauge.width * Math.max(0, Math.min(1, gauge.fraction))
        height: gauge.height
        radius: gauge.radius
        color: gauge.accent
        Behavior on width {
            enabled: gauge.animationDuration > 0
            NumberAnimation { duration: gauge.animationDuration; easing.type: Easing.OutCubic }
        }
    }
}
