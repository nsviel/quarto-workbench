import QtQuick
import QtQuick.Layouts
import "../ui" as Shared

// One line of text asked over the window.
Rectangle {
    id: root
    visible: false
    color: "#a0000000"
    property var done: null

    function ask(title, value, callback) {
        heading.text = title;
        field.text = value;
        done = callback;
        visible = true;
        field.forceActiveFocus();
        field.selectAll();
    }

    function finish(accepted) {
        visible = false;
        const callback = done;
        done = null;
        if (accepted && callback && field.text.trim())
            callback(field.text.trim());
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
                Layout.fillWidth: true
                onAccepted: root.finish(true)
                Keys.onEscapePressed: root.finish(false)
            }
        }
    }
}
