pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../ui" as Shared

// A transfer that met different files under the names it brings: nothing is written until chosen.
Rectangle {
    id: root
    visible: false
    color: Shared.Config.modalScrim
    property var request: null
    property var files: []
    property string destination: ""
    signal chosen(var request)
    signal cancelled()

    function ask(value, found, where) {
        request = value;
        files = found;
        destination = where;
        visible = true;
        forceActiveFocus();
    }

    // "rename" keeps both, "reuse" takes the file already there, "" gives the transfer up.
    function finish(choice) {
        visible = false;
        const asked = request;
        request = null;
        if (!asked)
            return;
        if (!choice) {
            cancelled();
            return;
        }
        const choices = Object.assign({}, asked.choices);
        for (const file of files)
            choices[file.key] = choice;
        chosen(Object.assign({}, asked, {choices}));
    }

    Keys.onEscapePressed: finish("")

    MouseArea { anchors.fill: parent }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(560, parent.width - 40)
        height: form.implicitHeight + 24
        color: Shared.Config.surfaceRaised
        border.color: Shared.Config.border
        ColumnLayout {
            id: form
            x: 12
            y: 12
            width: parent.width - 24
            spacing: Shared.Config.controlSpacing
            Shared.Caption {
                Layout.fillWidth: true
                text: "Different files of the same name in " + root.destination
                font.bold: true
                wrapMode: Text.Wrap
            }
            Shared.Caption {
                objectName: "conflictFiles"
                Layout.fillWidth: true
                text: root.files.slice(0, 8).map(file => file.name).join("\n")
                    + (root.files.length > 8 ? "\n… and " + (root.files.length - 8) + " more" : "")
                wrapMode: Text.WrapAnywhere
            }
            RowLayout {
                Item { Layout.fillWidth: true }
                Shared.PopupActionButton { text: "Cancel"; onClicked: root.finish("") }
                Shared.PopupActionButton {
                    text: "Use the files there"
                    tooltip: "The transferred slides show what the destination already has"
                    onClicked: root.finish("reuse")
                }
                Shared.PopupActionButton {
                    text: "Keep both"
                    primary: true
                    tooltip: "Copy under a new name and point the transferred slides to it"
                    onClicked: root.finish("rename")
                }
            }
        }
    }
}
