import QtQuick
import QtQuick.Controls
import ".." as Shared

TextField {
    id: field
    implicitHeight: Math.max(contentHeight + topPadding + bottomPadding, Shared.Config.actionHeight)
    leftPadding: Shared.Config.controlSpacing
    rightPadding: leftPadding
    color: Shared.Config.text
    placeholderTextColor: Shared.Config.textMuted
    selectionColor: Shared.Config.accentSurface
    selectedTextColor: Shared.Config.textPrimary
    font.family: Shared.Config.fontFamily
    font.pixelSize: Shared.Config.popupFontBody
    opacity: enabled ? 1 : Shared.Config.disabledOpacity

    background: Rectangle {
        radius: Shared.Config.controlRadius
        color: Shared.Config.surfaceRaised
        border.width: Shared.Config.borderWidth
        border.color: field.activeFocus ? Shared.Config.accent : Shared.Config.border
    }
}
