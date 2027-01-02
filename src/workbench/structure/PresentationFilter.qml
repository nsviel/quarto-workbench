pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// Which presentations Overview shows, one switch each. Apart from the active one, which a click on
// a name chooses; nothing is written in them.
Shared.PopupActionButton {
    id: root

    required property var backend
    required property var app
    readonly property var entries: app.presentations.map(item => {
        const found = Logic.stats(item, backend.trees);
        const rendered = app.renderNumbering(item.path);
        return {path: item.path, label: Logic.title(item, backend.trees),
            name: app.shortNames[item.path] ?? item.label, relative: item.relative,
            shown: !app.excluded.includes(item.path),
            slides: found ? Logic.presentationCount({slides: found.visible, hiddenSlides: found.hidden}, rendered) : ""};
    })
    readonly property var totals: Logic.totals(app.presentations, backend.trees, path => app.renderNumbering(path))
    readonly property var shownTotals: Logic.totals(app.displayed, backend.trees, path => app.renderNumbering(path))
    readonly property alias popup: popup

    compact: true
    quiet: true
    text: "Presentations " + app.displayed.length + "/" + entries.length + " ▾"
    tooltip: "Presentations shown in Overview"
    buttonColor: popup.opened ? Shared.Config.surfaceHover : "transparent"
    onClicked: popup.opened ? popup.close() : popup.open()

    Popup {
        id: popup
        objectName: "filterPopup"
        popupType: Popup.Item
        x: root.width - width
        y: root.height
        width: 340
        padding: Shared.Config.controlSpacing
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
        background: Rectangle {
            color: Shared.Config.surfaceRaised
            border.color: Shared.Config.border
        }

        contentItem: Column {
            spacing: Shared.Config.compactSpacing

            // The project as a whole, then what is shown of it.
            Shared.Caption {
                objectName: "projectTotal"
                width: parent.width
                text: Logic.plural(root.totals.presentations, "presentation") + " · "
                    + Logic.totalsText(root.totals)
                color: Shared.Config.textSecondary
                font.pixelSize: Shared.Config.popupFontMini
            }
            Shared.Caption {
                objectName: "projectHidden"
                visible: root.totals.hidden > 0
                width: parent.width
                text: root.totals.hidden + " hidden in source"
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
                        + Logic.totalsText(root.shownTotals)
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

            ListView {
                id: list
                width: parent.width
                height: Math.min(8, root.entries.length) * 34
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                // A count, so that the scroll outlives a change of the entries.
                model: root.entries.length
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Rectangle {
                    id: line
                    required property int index
                    readonly property var entry: root.entries[index]
                        ?? ({path: "", label: "", name: "", relative: "", shown: true, slides: ""})
                    readonly property bool current: entry.path === root.app.doc
                    objectName: "filterEntry"
                    width: list.width
                    height: 34
                    color: current ? Shared.Config.accentSurface
                        : pointer.containsMouse ? Shared.Config.surfaceHover : "transparent"

                    MouseArea {
                        id: pointer
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: root.app.showPresentation(line.entry.path)
                    }
                    Shared.PopupActionButton {
                        objectName: "displayToggle"
                        x: 2
                        anchors.verticalCenter: parent.verticalCenter
                        compact: true
                        quiet: true
                        glyph: line.entry.shown ? "\uea70" : "\ueae7"
                        foreground: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
                        tooltip: line.entry.shown ? "Shown in Overview: leave it out" : "Left out of Overview: show it"
                        onClicked: root.app.toggleDisplayed(line.entry.path)
                    }
                    Shared.Caption {
                        objectName: "entryName"
                        x: 34
                        anchors.verticalCenter: parent.verticalCenter
                        width: total.x - x - 8
                        text: line.entry.label
                        color: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
                    }
                    Shared.Caption {
                        id: total
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: line.entry.slides ?? ""
                        color: Shared.Config.textMuted
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                    Shared.StatusTooltip {
                        visible: pointer.containsMouse
                        text: line.entry.relative
                    }
                }
            }
        }
    }
}
