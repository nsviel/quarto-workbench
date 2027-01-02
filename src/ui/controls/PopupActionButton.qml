import QtQuick
import QtQuick.Controls
import ".." as Shared

Button {
    id: button

    property bool primary: false
    property bool selected: false
    property string glyph: ""
    property bool iconOnly: glyph.length > 0
    property bool quiet: false
    property bool compact: false
    property real cornerRadius: Shared.Config.controlRadius
    property color foreground: danger ? Shared.Config.buttonDangerText
        : Shared.Config.textPrimary
    property string tooltip: ""
    property int minimumWidth: 0
    property bool danger: false
    property color buttonColor: primary ? Shared.Config.accentSurface
        : selected ? Shared.Config.secondaryTabSelection
        : quiet ? "transparent" : Shared.Config.surfaceControl
    property color pressedColor: Shared.Config.surfaceHover
    property color hoverColor: primary || selected ? Shared.Config.accentHover : Shared.Config.surfaceHover

    implicitWidth: Math.max(minimumWidth, iconOnly ? implicitHeight : buttonLabel.implicitWidth + 2 * Shared.Config.controlSpacing)
    implicitHeight: compact ? Shared.Config.controlHeight : Shared.Config.actionHeight
    opacity: enabled ? 1 : Shared.Config.disabledOpacity
    Accessible.name: tooltip || text
    focusPolicy: Qt.TabFocus
    hoverEnabled: true
    font.family: button.glyph.length > 0 ? Shared.Config.iconFontFamily : Shared.Config.fontFamily
    font.pixelSize: iconOnly ? Shared.Config.iconSize : Shared.Config.controlFontSize
    font.weight: primary ? Font.Bold : Font.Normal

    contentItem: Text {
        id: buttonLabel
        text: button.glyph || button.text
        elide: Text.ElideRight
        textFormat: Text.PlainText
        color: button.foreground
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        font.family: button.font.family
        font.pixelSize: button.font.pixelSize
        font.weight: button.font.weight
    }

    background: Rectangle {
        radius: button.cornerRadius
        color: button.danger && (button.down || button.hovered)
            ? Shared.Config.buttonDangerHover
            : button.down ? button.pressedColor
            : button.hovered ? button.hoverColor
            : button.buttonColor
        border.width: button.visualFocus ? Shared.Config.borderWidth : 0
        border.color: Shared.Config.focusRing
        Behavior on color { ColorAnimation { duration: Shared.Config.feedbackDuration } }
    }

    Shared.StatusTooltip {
        visible: button.tooltip.length > 0 && (button.hovered || button.visualFocus)
        text: button.tooltip
    }
}
