import QtQuick
import QMLTermWidget 2.0

QMLTermWidget {
    id: view

    property bool inputEnabled: false
    property bool forwardMouseMotion: false

    MouseArea {
        anchors.fill: parent
        enabled: view.inputEnabled && view.forwardMouseMotion
        acceptedButtons: Qt.RightButton
        hoverEnabled: enabled
        onPositionChanged: mouse => {
            const metrics = view.fontMetrics;
            if (!view.terminalUsesMouse || metrics.width <= 0 || metrics.height <= 0)
                return;
            const column = Math.floor((mouse.x + metrics.width / 2 - 1) / metrics.width) + 1;
            const line = Math.floor((mouse.y - 1) / metrics.height) + 1;
            view.session.sendText("\u001b[<35;" + column + ";" + line + "M");
        }
        onPressed: mouse => view.simulateMousePress(mouse.x, mouse.y,
            Qt.RightButton, Qt.RightButton, mouse.modifiers)
        onReleased: mouse => view.simulateMouseRelease(mouse.x, mouse.y,
            Qt.RightButton, Qt.NoButton, mouse.modifiers)
    }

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
