import QtQuick
import "../../ui" as Shared

// Painted above the source and below the insertion indicator.
Rectangle {
    objectName: "dragSourceVeil"
    anchors.fill: parent
    radius: parent.radius ?? 0
    color: Qt.alpha(Shared.Config.surface, 0.55)
}
