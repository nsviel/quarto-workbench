pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared

// A choice among icons as one control, the chosen one filled. It only shows the choice it is given
// and asks for another.
Rectangle {
    id: control

    required property var entries       // [{name, glyph, label?, tooltip?}]
    required property int current
    property int segmentWidth: 40
    signal chosen(int index)

    implicitWidth: segments.width + 2 * Shared.Config.borderWidth
    implicitHeight: Shared.Config.controlHeight
    color: Shared.Config.surface
    border.width: Shared.Config.borderWidth
    border.color: Shared.Config.border

    Row {
        id: segments
        x: Shared.Config.borderWidth
        y: Shared.Config.borderWidth

        Repeater {
            model: control.entries
            delegate: Shared.PopupActionButton {
                required property var modelData
                required property int index
                readonly property bool active: control.current === index

                objectName: modelData.name
                implicitWidth: control.segmentWidth
                implicitHeight: control.height - 2 * Shared.Config.borderWidth
                glyph: modelData.glyph
                tooltip: modelData.tooltip ?? ""
                Accessible.name: modelData.label ?? tooltip
                buttonColor: active ? Shared.Config.accentSurface : "transparent"
                hoverColor: active ? Shared.Config.accentHover : Shared.Config.surfaceHover
                pressedColor: hoverColor
                foreground: active ? Shared.Config.textPrimary : Shared.Config.textSecondary
                Accessible.role: Accessible.RadioButton
                Accessible.checked: active
                onClicked: control.chosen(index)
            }
        }
    }
}
