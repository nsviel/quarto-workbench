pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../ui" as Shared

// Organide's compact composer picker on Workbench's preference popup.
Shared.PreferenceChoice {
    id: picker

    property string glyph: ""
    implicitHeight: Shared.Config.controlHeight
    implicitWidth: label.implicitWidth + leftPadding + rightPadding
    Layout.preferredWidth: implicitWidth
    Layout.maximumWidth: 110
    leftPadding: 6
    rightPadding: indicator.width + Shared.Config.controlSpacing + 2

    contentItem: RowLayout {
        id: label
        spacing: Shared.Config.compactSpacing

        Text {
            visible: picker.glyph.length > 0
            text: picker.glyph
            font.family: Shared.Config.iconFontFamily
            font.pixelSize: Shared.Config.iconSize
            color: Shared.Config.textSecondary
        }

        Text {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            text: picker.displayText
            font: picker.font
            color: picker.enabled ? Shared.Config.text : Shared.Config.textMuted
            textFormat: Text.PlainText
            elide: Text.ElideRight
        }
    }

    background: Rectangle {
        radius: height / 2
        color: picker.hovered || picker.activeFocus || picker.popup.visible
            ? Shared.Config.surfaceHover : "transparent"
    }
}
