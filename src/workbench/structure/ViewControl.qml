pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared
import "../Logic.js" as Logic

// The three modes of Overview. It only shows the mode it is given and asks for another: the window
// holds it.
Row {
    id: control

    required property string mode
    signal chosen(string mode)

    Repeater {
        model: [
            {glyph: "󰙅", name: "Structure"},
            {glyph: "󰕰", name: "Blocks"},
            {glyph: "󰋩", name: "Thumbnails"}
        ]
        delegate: Shared.PopupActionButton {
            required property var modelData
            required property int index
            readonly property bool active: control.mode === Logic.MODES[index]

            objectName: "mode" + modelData.name
            compact: true
            quiet: true
            glyph: modelData.glyph
            tooltip: modelData.name
            buttonColor: active ? Shared.Config.accentSurface : "transparent"
            hoverColor: active ? Shared.Config.accentHover : Shared.Config.surfaceHover
            foreground: active ? Shared.Config.textPrimary : Shared.Config.textSecondary
            Accessible.role: Accessible.RadioButton
            Accessible.checked: active
            onClicked: control.chosen(Logic.MODES[index])
        }
    }
}
