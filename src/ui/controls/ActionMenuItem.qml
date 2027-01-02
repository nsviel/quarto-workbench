import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ".." as Shared

MenuItem {
    id: action
    property string glyph: ""
    property string shortcut: ""
    property bool danger: false
    property bool separator: false
    readonly property color ink: !enabled ? Shared.Config.textMuted
        : danger ? Shared.Config.danger : Shared.Config.text

    height: !visible ? 0 : separator ? Shared.Config.controlSpacing + Shared.Config.borderWidth
        : Shared.Config.controlHeight
    leftPadding: Shared.Config.controlSpacing
    rightPadding: Shared.Config.controlSpacing

    hoverEnabled: true

    component Part: Text {
        textFormat: Text.PlainText
        color: action.ink
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.controlFontSize
        verticalAlignment: Text.AlignVCenter
    }
    contentItem: RowLayout {
        visible: !action.separator
        spacing: Shared.Config.controlSpacing
        Part {
            visible: action.glyph !== ""
            Layout.preferredWidth: Shared.Config.iconSize
            font.family: Shared.Config.iconFontFamily
            text: action.glyph
        }
        Part { Layout.fillWidth: true; text: action.text; elide: Text.ElideRight }
        Part { visible: action.shortcut !== ""; text: action.shortcut; color: Shared.Config.textMuted }
    }
    background: Shared.RowBackground {
        highlighted: (action.highlighted || action.hovered) && action.enabled && !action.separator
        border.width: !action.separator && (action.visualFocus
            || (action.activeFocus && action.highlighted && !action.hovered)) ? Shared.Config.borderWidth : 0
        border.color: Shared.Config.focusRing
        Shared.Separator {
            visible: action.separator
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.right: parent.right
        }
    }
}
