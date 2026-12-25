pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared

// The two modes of the centre as one segmented control, the active one filled. It only shows the
// mode it is given and asks for another: the window holds it.
Rectangle {
    id: modes

    required property bool overview
    signal chosen(bool overview)

    implicitWidth: segments.width + 2 * Shared.Config.borderWidth
    implicitHeight: Shared.Config.controlHeight
    color: Shared.Config.surface
    border.width: Shared.Config.borderWidth
    border.color: Shared.Config.border

    component Segment: Shared.PopupActionButton {
        required property bool active

        implicitWidth: 40
        implicitHeight: modes.height - 2 * Shared.Config.borderWidth
        buttonColor: active ? Shared.Config.accentSurface : "transparent"
        hoverColor: active ? Shared.Config.accentHover : Shared.Config.surfaceHover
        pressedColor: hoverColor
        foreground: active ? Shared.Config.textPrimary : Shared.Config.textSecondary
        Accessible.role: Accessible.RadioButton
        Accessible.checked: active
    }

    Row {
        id: segments
        x: Shared.Config.borderWidth
        y: Shared.Config.borderWidth

        Segment {
            objectName: "editorMode"
            active: !modes.overview
            glyph: "\uebf7"
            tooltip: "Editor"
            onClicked: modes.chosen(false)
        }
        Segment {
            objectName: "overviewMode"
            active: modes.overview
            glyph: "\ueb86"
            tooltip: "Overview (Ctrl+Shift+O)"
            onClicked: modes.chosen(true)
        }
    }
}
