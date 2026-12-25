import QtQuick
import QMLTermWidget 2.0

QMLTermWidget {
    id: view

    property bool inputEnabled: false

    Shortcut {
        sequence: "Ctrl+Shift+C"
        enabled: view.inputEnabled && view.activeFocus
        context: Qt.WindowShortcut
        onActivated: view.copyClipboard()
    }

    Shortcut {
        sequence: "Ctrl+Shift+V"
        enabled: view.inputEnabled && view.activeFocus
        context: Qt.WindowShortcut
        onActivated: view.pasteClipboard()
    }
}
