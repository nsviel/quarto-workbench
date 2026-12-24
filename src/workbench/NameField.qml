import QtQuick
import "../core/ui" as Shared

// A name edited where it is read: plain text until clicked, a field while it has the keyboard.
// Enter or leaving it renames, Escape gives the name back.
Shared.ThemeField {
    id: field

    // {doc, id, text shown, value edited, editable}, or null.
    property var subject: null
    property color tone: Shared.Config.textPrimary
    readonly property bool keepsKeyboard: true    // The slide preview does not take it on hover.
    property var edited: null                     // the subject as it was when editing began
    signal renamed(var subject, string value)
    signal done()                                 // Enter or Escape: the keyboard can go elsewhere

    function reset() {
        if (edited)
            return;
        text = subject?.text ?? "";
        cursorPosition = 0;
    }

    function finish(keep) {
        const before = edited;
        if (!before)
            return;
        const value = text.trim();
        edited = null;
        reset();
        if (keep && value !== before.value)
            renamed(before, value);
    }

    onSubjectChanged: reset()
    Component.onCompleted: reset()
    implicitHeight: 24
    implicitWidth: Math.ceil(contentWidth) + leftPadding + rightPadding + 2
    topPadding: 0
    bottomPadding: 0
    leftPadding: Shared.Config.compactSpacing
    verticalAlignment: TextInput.AlignVCenter
    readOnly: !subject?.editable
    activeFocusOnPress: !readOnly
    color: tone
    font.pixelSize: Shared.Config.popupFontSecondary
    placeholderText: edited ? "From the slide" : ""

    background: Rectangle {
        radius: Shared.Config.controlRadius
        color: field.edited ? Shared.Config.surfaceRaised : "transparent"
        border.width: field.edited ? Shared.Config.borderWidth : 0
        border.color: Shared.Config.accent
    }

    onActiveFocusChanged: {
        if (!activeFocus)
            finish(true);
        else if (!readOnly && !edited) {
            edited = subject;
            text = edited.value;
            Qt.callLater(selectAll);
        }
    }
    onAccepted: {
        finish(true);
        done();
    }
    Keys.onEscapePressed: {
        finish(false);
        done();
    }
}
