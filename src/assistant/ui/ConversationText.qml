import QtQuick
import "../../ui" as Shared

TextEdit {
    readOnly: true
    selectByMouse: true
    selectionColor: Shared.Config.accentSurface
    selectedTextColor: Shared.Config.textPrimary
    textFormat: TextEdit.PlainText
    wrapMode: TextEdit.Wrap
    color: Shared.Config.text
    font.family: Shared.Config.fontFamily
    font.pixelSize: Shared.Config.popupFontBody
}
