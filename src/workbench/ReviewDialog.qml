pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../ui" as Shared
import "Logic.js" as Logic

// Line by line review of a proposed replacement.
Rectangle {
    id: root
    visible: false
    color: Shared.Config.reviewScrim
    property var proposal: null
    property var done: null
    property var lines: []
    signal applied(var proposal)

    function open(value, callback) {
        if (!value)
            return;
        proposal = value;
        done = callback;
        const reviewed = [];
        if (value.extensionPlan) {
            for (const entry of value.extensionPlan)
                reviewed.push({mark: "", text: entry.path}, ...Logic.diff(entry.base ?? "", entry.text));
        }
        lines = value.extensionPlan ? reviewed : Logic.diff(value.base, value.text);
        visible = true;
        forceActiveFocus();
    }

    function close(apply) {
        visible = false;
        if (apply) {
            applied(proposal);
            done?.();
        }
        proposal = null;
        lines = [];
    }

    Keys.onEscapePressed: close(false)

    MouseArea { anchors.fill: parent }

    Rectangle {
        anchors.fill: parent
        anchors.margins: 40
        color: Shared.Config.surface
        border.color: Shared.Config.border
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            Shared.Caption {
                Layout.fillWidth: true
                text: "Proposed changes · " + (root.proposal?.title ?? "")
                font.bold: true
            }
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: root.lines
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}
                delegate: Rectangle {
                    id: change
                    required property var modelData
                    width: ListView.view.width
                    height: Math.max(18, source.implicitHeight)
                    color: modelData.mark === "+" ? Shared.Config.additionSurface : modelData.mark === "-" ? Shared.Config.dangerSurface
                        : "transparent"
                    Text {
                        id: source
                        width: parent.width
                        text: change.modelData.mark + " " + change.modelData.text
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: Shared.Config.text
                        font.family: Shared.Config.codeFontFamily
                        font.pixelSize: Shared.Config.popupFontSecondary
                    }
                }
            }
            RowLayout {
                Item { Layout.fillWidth: true }
                Shared.PopupActionButton { text: "Discard"; onClicked: root.close(false) }
                Shared.PopupActionButton { text: "Apply"; primary: true; onClicked: root.close(true) }
            }
        }
    }
}
