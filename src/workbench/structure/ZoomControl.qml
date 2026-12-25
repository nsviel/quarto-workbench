pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared
import "../Logic.js" as Logic

// The semantic zoom of the Overview, from presentations to pictures of slides. It only shows the
// level it is given and asks for another: the window holds it.
Row {
    id: zoom

    required property string level
    signal chosen(string level)

    Repeater {
        model: [
            {glyph: "󰈙", name: "Presentations"},
            {glyph: "󰕰", name: "Blocks"},
            {glyph: "󰉹", name: "Slides"},
            {glyph: "󰋩", name: "Previews"}
        ]
        delegate: Shared.PopupActionButton {
            required property var modelData
            required property int index
            readonly property bool active: zoom.level === Logic.LEVELS[index]

            objectName: "zoom" + modelData.name
            compact: true
            quiet: true
            glyph: modelData.glyph
            tooltip: modelData.name + " (Ctrl+wheel)"
            buttonColor: active ? Shared.Config.accentSurface : "transparent"
            hoverColor: active ? Shared.Config.accentHover : Shared.Config.surfaceHover
            foreground: active ? Shared.Config.textPrimary : Shared.Config.textSecondary
            Accessible.role: Accessible.RadioButton
            Accessible.checked: active
            onClicked: zoom.chosen(Logic.LEVELS[index])
        }
    }
}
