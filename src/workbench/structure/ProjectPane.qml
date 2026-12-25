pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The left column in Overview: the presentations of the project, by title and path. Choosing one
// makes it active and brings its column into view.
Rectangle {
    id: root

    required property var backend
    required property var app
    readonly property var entries: app.presentations.map(item => ({path: item.path,
        label: Logic.title(item, backend.trees), relative: item.relative,
        slides: Logic.stats(item, backend.trees)?.visible ?? null}))
    readonly property var totals: Logic.totals(app.presentations, backend.trees)

    color: Shared.Config.surfacePanel

    onEntriesChanged: list.fit()

    // ↑ and ↓ go from one presentation to the next.
    function step(direction) {
        const next = entries[entries.findIndex(entry => entry.path === app.doc) + direction];
        if (next)
            app.showPresentation(next.path);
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

    // The project as a whole, under its header.
    Column {
        id: summary
        anchors.top: header.bottom
        x: 12
        width: parent.width - 24
        topPadding: 4
        bottomPadding: 4
        Shared.Caption {
            objectName: "projectTotal"
            width: parent.width
            text: Logic.plural(root.totals.presentations, "presentation") + " · "
                + Logic.plural(root.totals.visible + root.totals.hidden, "slide")
            color: Shared.Config.textSecondary
            font.pixelSize: Shared.Config.popupFontMini
        }
        Shared.Caption {
            objectName: "projectHidden"
            visible: root.totals.hidden > 0
            width: parent.width
            text: root.totals.visible + " visible · " + root.totals.hidden + " hidden"
            color: Shared.Config.textMuted
            font.pixelSize: Shared.Config.popupFontMini
        }
    }

    ListView {
        id: list
        anchors.fill: parent
        anchors.topMargin: header.height + summary.height
        clip: true
        // A count, so that the scroll outlives a change of the entries; a changed count would still
        // start the list over, so it is put back where it was.
        function fit() {
            if (model === root.entries.length)
                return;
            const at = contentY - originY;
            model = root.entries.length;
            forceLayout();
            contentY = originY + Math.max(0, Math.min(at, contentHeight - height));
        }
        Component.onCompleted: fit()
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        Keys.onUpPressed: root.step(-1)
        Keys.onDownPressed: root.step(1)

        delegate: Rectangle {
            id: line
            required property int index
            readonly property var entry: root.entries[index] ?? ({path: "", label: "", relative: "", slides: null})
            readonly property bool current: entry.path === root.app.doc
            objectName: "projectEntry"
            width: list.width
            height: 40
            color: current ? Shared.Config.accentSurface
                : pointer.containsMouse ? Shared.Config.surfaceHover : "transparent"

            Shared.Caption {
                anchors.left: parent.left
                anchors.leftMargin: 12
                anchors.right: total.left
                anchors.rightMargin: 8
                y: 3
                text: line.entry.label
                font.bold: true
                color: Shared.Config.textPrimary
            }
            Shared.Caption {
                anchors.left: parent.left
                anchors.leftMargin: 12
                anchors.right: total.left
                anchors.rightMargin: 8
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 3
                text: line.entry.relative
                elide: Text.ElideLeft
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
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
            // How much it shows, beside the largest presentation of the project.
            Rectangle {
                objectName: "volumeBar"
                x: 12
                anchors.bottom: parent.bottom
                width: root.totals.largest ? Math.round((parent.width - 24) * (line.entry.slides ?? 0)
                    / root.totals.largest) : 0
                height: 2
                color: line.current ? Shared.Config.accent : Shared.Config.textMuted
                opacity: 0.6
            }
            MouseArea {
                id: pointer
                anchors.fill: parent
                hoverEnabled: true
                onClicked: {
                    list.forceActiveFocus();
                    root.app.showPresentation(line.entry.path);
                }
            }
        }
    }
}
