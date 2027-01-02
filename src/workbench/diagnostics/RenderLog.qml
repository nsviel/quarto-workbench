import QtQuick
import QtQuick.Controls
import "../../ui" as Shared

ScrollView {
    id: root

    required property var backend
    clip: true

    TextArea {
        readOnly: true
        selectByMouse: true
        textFormat: TextEdit.PlainText
        wrapMode: TextEdit.Wrap
        text: root.backend.renderStatus.log || "No render yet."
        color: root.backend.renderStatus.state === "error" ? Shared.Config.textPrimary : Shared.Config.textSecondary
        font.family: Shared.Config.codeFontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
        background: null
    }
}
