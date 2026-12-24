pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

Column {
    id: root

    required property var login
    required property string provider
    property bool canResume: false
    property bool resumeEnabled: true
    signal resumeRequested()

    readonly property string phase: login?.provider === provider ? login.phase : ""
    spacing: Config.controlSpacing

    Text {
        width: parent.width
        visible: text.length > 0
        text: root.phase === "browser" ? "Finish signing in in your browser."
            : root.phase === "terminal" ? "Follow the provider’s instructions in Terminal."
            : root.phase === "verifying" ? "Checking sign-in…"
            : root.phase === "failed" ? "Sign-in did not complete." : ""
        wrapMode: Text.Wrap
        color: Config.textMuted
        font.family: Config.fontFamily
        font.pixelSize: Config.popupFontCaption
    }

    RowLayout {
        width: parent.width
        spacing: Config.controlSpacing

        PopupActionButton {
            visible: !root.canResume && (!root.phase || root.phase === "failed" || root.phase === "ready")
            enabled: !root.login?.busy
            text: "Sign in"
            onClicked: root.login.start(root.provider)
        }
        PopupActionButton {
            visible: !root.canResume && (root.phase === "browser" || root.phase === "failed")
            text: root.provider === "codex" ? "Use device code in Terminal" : "Continue in Terminal"
            onClicked: root.login.useTerminal(root.provider)
        }
        PopupActionButton {
            visible: root.phase === "browser"
            text: "Cancel"
            onClicked: root.login.cancel()
        }
        PopupActionButton {
            visible: root.canResume
            primary: true
            enabled: root.resumeEnabled
            text: "Resume request"
            onClicked: root.resumeRequested()
        }
    }
}
