pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The left column in Overview: the presentations of the project, and the documents of those that
// have several. Choosing one makes it active and brings its column into view.
Rectangle {
    id: root

    required property var backend
    required property var app
    readonly property var entries: {
        const result = [];
        for (const presentation of app.presentations) {
            const own = backend.documents.filter(item => item.root === presentation.root);
            result.push({root: presentation.root, doc: "", label: presentation.label,
                slides: Logic.slideCount(own, backend.trees)});
            if (own.length > 1)
                for (const document of own)
                    result.push({root: presentation.root, doc: document.path, label: document.label,
                        slides: Logic.slideCount([document], backend.trees)});
        }
        return result;
    }

    color: Shared.Config.surfacePanel

    function isCurrent(entry) {
        return entry.doc ? entry.doc === app.doc : entry.root === app.presentation;
    }

    function choose(entry) {
        if (entry.doc)
            app.showDocument(entry.doc);
        else
            app.showPresentation(entry.root);
    }

    // ↑ and ↓ go from one presentation to the next.
    function step(direction) {
        const all = entries.filter(entry => !entry.doc);
        const next = all[all.findIndex(entry => entry.root === app.presentation) + direction];
        if (next)
            choose(next);
    }

    Rectangle {
        id: header
        width: parent.width
        height: Shared.Config.tabHeight + Shared.Config.compactSpacing
        color: Shared.Config.surfaceHeader
        Shared.PanelHeader {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Shared.Config.compactSpacing
            anchors.leftMargin: 0
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 0
            height: Shared.Config.tabHeight
            title: "Project"
            glyph: ""
        }
    }

    ListView {
        id: list
        anchors.fill: parent
        anchors.topMargin: header.height
        clip: true
        // A count, so that the scroll outlives a change of the entries.
        model: root.entries.length
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        Keys.onUpPressed: root.step(-1)
        Keys.onDownPressed: root.step(1)

        delegate: Rectangle {
            id: line
            required property int index
            readonly property var entry: root.entries[index] ?? ({root: "", doc: "", label: "", slides: null})
            readonly property bool current: root.isCurrent(entry)
            objectName: "projectEntry"
            width: list.width
            height: 28
            color: current ? Shared.Config.accentSurface
                : pointer.containsMouse ? Shared.Config.surfaceHover : "transparent"

            Shared.Caption {
                anchors.left: parent.left
                anchors.leftMargin: line.entry.doc ? 28 : 12
                anchors.right: total.left
                anchors.rightMargin: 8
                height: parent.height
                text: line.entry.label
                font.bold: !line.entry.doc
                color: line.entry.doc ? Shared.Config.textSecondary : Shared.Config.textPrimary
            }
            Shared.Caption {
                id: total
                anchors.right: parent.right
                anchors.rightMargin: 12
                height: parent.height
                text: line.entry.slides ?? ""
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
            }
            MouseArea {
                id: pointer
                anchors.fill: parent
                hoverEnabled: true
                onClicked: {
                    list.forceActiveFocus();
                    root.choose(line.entry);
                }
            }
        }
    }
}
