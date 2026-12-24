import QtQuick
import "../core/ui" as Shared

Text {
    textFormat: Text.PlainText
    elide: Text.ElideRight
    color: Shared.Config.text
    font.family: Shared.Config.fontFamily
    font.pixelSize: Shared.Config.popupFontSecondary
    verticalAlignment: Text.AlignVCenter
}
