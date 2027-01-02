import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../ui" as Shared

// Text asked over the window: one line, or several with `write`.
Rectangle {
    id: root
    visible: false
    color: Shared.Config.modalScrim
    property var done: null
    property Item restoreFocus: null
    property bool long: false
    property bool allowEmpty: false

    function ask(title, value, callback, empty = false, focusItem = null) {
        restoreFocus = focusItem;
        long = false;
        allowEmpty = empty;
        heading.text = title;
        field.text = value;
        done = callback;
        visible = true;
        field.forceActiveFocus();
        field.selectAll();
    }

    // Several lines, which may be emptied: Ctrl+Enter keeps them.
    function write(title, value, callback) {
        restoreFocus = null;
        long = true;
        heading.text = title;
        area.text = value;
        done = callback;
        visible = true;
        area.forceActiveFocus();
        area.cursorPosition = area.length;
    }

    function finish(accepted) {
        visible = false;
        const callback = done;
        const focusItem = restoreFocus;
        done = null;
        restoreFocus = null;
        if (accepted && callback) {
            if (long)
                callback(area.text.replace(/^\n+|\s+$/g, ""));
            else if (allowEmpty || field.text.trim())
                callback(field.text.trim());
        }
        focusItem?.forceActiveFocus();
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.finish(false)
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(460, parent.width - 40)
        height: form.implicitHeight + 24
        color: Shared.Config.surfaceRaised
        border.color: Shared.Config.border
        MouseArea { anchors.fill: parent }
        ColumnLayout {
            id: form
            x: 12
            y: 12
            width: parent.width - 24
            Shared.Caption { id: heading }
            Shared.ThemeField {
                id: field
                visible: !root.long
                Layout.fillWidth: true
                onAccepted: root.finish(true)
                Keys.onEscapePressed: root.finish(false)
            }
            ScrollView {
                visible: root.long
                Layout.fillWidth: true
                Layout.preferredHeight: 160
                TextArea {
                    id: area
                    objectName: "promptArea"
                    wrapMode: TextEdit.Wrap
                    color: Shared.Config.text
                    selectionColor: Shared.Config.accentSurface
                    selectedTextColor: Shared.Config.textPrimary
                    placeholderText: "What this block is for"
                    placeholderTextColor: Shared.Config.textMuted
                    font.family: Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontBody
                    background: Rectangle {
                        color: Shared.Config.surfaceWork
                        border.width: Shared.Config.borderWidth
                        border.color: area.activeFocus ? Shared.Config.accent : Shared.Config.border
                    }
                    Keys.onEscapePressed: root.finish(false)
                    Keys.onPressed: event => {
                        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                && event.modifiers & Qt.ControlModifier) {
                            event.accepted = true;
                            root.finish(true);
                        }
                    }
                }
            }
            RowLayout {
                visible: root.long
                Layout.fillWidth: true
                Shared.Caption {
                    Layout.fillWidth: true
                    text: "Ctrl+Enter saves · Esc cancels"
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMini
                }
                Shared.PopupActionButton {
                    text: "Cancel"
                    compact: true
                    onClicked: root.finish(false)
                }
                Shared.PopupActionButton {
                    text: "Save"
                    compact: true
                    primary: true
                    onClicked: root.finish(true)
                }
            }
        }
    }
}
