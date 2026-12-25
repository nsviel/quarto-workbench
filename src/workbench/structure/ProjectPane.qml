pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The left column in Overview: the presentations of the project. Choosing one makes it active and
// brings it into view; the eye before it says whether Overview shows it, whichever is active.
Rectangle {
    id: root

    required property var backend
    required property var app
    readonly property var entries: app.presentations.map(item => ({path: item.path,
        label: Logic.title(item, backend.trees), name: app.shortNames[item.path] ?? item.label,
        relative: item.relative, shown: !app.excluded.includes(item.path),
        slides: Logic.stats(item, backend.trees)?.visible ?? null}))
    readonly property var totals: Logic.totals(app.presentations, backend.trees)
    readonly property var shownTotals: Logic.totals(app.displayed, backend.trees)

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

    // The project as a whole, under its header, then what Overview shows of it.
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
        Item {
            width: parent.width
            height: Shared.Config.controlHeight
            Shared.Caption {
                objectName: "projectShown"
                anchors.left: parent.left
                anchors.right: choices.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.shownTotals.presentations + " shown · "
                    + Logic.plural(root.shownTotals.visible + root.shownTotals.hidden, "slide")
                color: Shared.Config.textPrimary
                font.pixelSize: Shared.Config.popupFontMini
            }
            Row {
                id: choices
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                Shared.PopupActionButton {
                    objectName: "showAll"
                    compact: true
                    quiet: true
                    text: "All"
                    tooltip: "Show every presentation in Overview"
                    enabled: root.app.displayed.length < root.entries.length
                    onClicked: root.app.displayAll(true)
                }
                Shared.PopupActionButton {
                    objectName: "showNone"
                    compact: true
                    quiet: true
                    text: "None"
                    tooltip: "Show no presentation in Overview"
                    enabled: root.app.displayed.length > 0
                    onClicked: root.app.displayAll(false)
                }
            }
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
            readonly property var entry: root.entries[index]
                ?? ({path: "", label: "", name: "", relative: "", shown: true, slides: null})
            readonly property bool current: entry.path === root.app.doc
            objectName: "projectEntry"
            width: list.width
            height: 52
            color: current ? Shared.Config.accentSurface
                : pointer.containsMouse ? Shared.Config.surfaceHover : "transparent"

            // The active presentation, whether Overview shows it or not.
            Rectangle {
                visible: line.current
                width: 3
                height: parent.height
                color: Shared.Config.accent
            }
            Shared.Caption {
                anchors.left: parent.left
                anchors.leftMargin: 34
                anchors.right: total.left
                anchors.rightMargin: 8
                y: 5
                text: line.entry.label
                font.bold: true
                color: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
            }
            Shared.Caption {
                objectName: "entryName"
                anchors.left: parent.left
                anchors.leftMargin: 34
                anchors.right: total.left
                anchors.rightMargin: 8
                y: 23
                text: line.entry.name
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
            }
            Shared.Caption {
                id: total
                anchors.right: parent.right
                anchors.rightMargin: 12
                y: 5
                text: line.entry.slides ?? ""
                color: Shared.Config.textMuted
                font.pixelSize: Shared.Config.popupFontMini
            }
            // How much it shows, beside the largest presentation of the project.
            Shared.Gauge {
                objectName: "volumeBar"
                x: 34
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 5
                width: parent.width - 46
                height: 6
                fraction: root.totals.largest ? (line.entry.slides ?? 0) / root.totals.largest : 0
                accent: line.current ? Shared.Config.accent : Shared.Config.textMuted
                opacity: line.entry.shown ? 1 : 0.45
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
            Shared.StatusTooltip {
                visible: pointer.containsMouse
                text: line.entry.relative
            }
            Shared.PopupActionButton {
                objectName: "displayToggle"
                x: 4
                y: 3
                compact: true
                quiet: true
                glyph: line.entry.shown ? "\uea70" : "\ueae7"
                foreground: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
                tooltip: line.entry.shown ? "Shown in Overview: leave it out" : "Left out of Overview: show it"
                onClicked: root.app.toggleDisplayed(line.entry.path)
            }
        }
    }
}
