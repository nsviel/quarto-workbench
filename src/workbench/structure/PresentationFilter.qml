pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// Each row controls whether its presentation is shown in Overview.
Shared.PopupActionButton {
    id: root

    required property var backend
    required property var app
    readonly property var entries: app.presentations.map(item => ({
        path: item.path,
        label: Logic.title(item, backend.trees),
        name: app.shortNames[item.path] ?? item.label,
        relative: item.relative,
        shown: !app.excluded.includes(item.path)
    }))
    readonly property alias popup: popup

    compact: true
    text: "󰓩  " + app.displayed.length + " / " + entries.length + "  ▾"
    font.family: Shared.Config.iconFontFamily
    tooltip: "Presentations shown in Overview"
    buttonColor: popup.opened ? Shared.Config.surfaceHover : Shared.Config.surfaceControl
    onClicked: popup.opened ? popup.close() : popup.open()

    Popup {
        id: popup
        objectName: "filterPopup"
        popupType: Popup.Item
        x: 0
        y: root.height
        width: 270
        padding: Shared.Config.controlSpacing
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
        background: Rectangle {
            color: Shared.Config.surfaceRaised
            radius: Shared.Config.controlRadius
        }

        contentItem: Column {
            spacing: Shared.Config.compactSpacing

            Shared.PanelHeader {
                objectName: "filterHeader"
                width: parent.width
                height: Shared.Config.controlHeight
                glyph: "󰓩"
                title: "Presentations"
                summary: root.app.displayed.length + "/" + root.entries.length
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Shared.Config.splitter
            }

            ListView {
                id: list
                width: parent.width
                height: Math.min(8, root.entries.length) * Shared.Config.selectionRowHeight
                    + Math.max(0, Math.min(8, root.entries.length) - 1) * spacing
                spacing: Shared.Config.compactSpacing
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                // A count, so that the scroll outlives a change of the entries.
                model: root.entries.length
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: ItemDelegate {
                    id: line
                    required property int index
                    readonly property var entry: root.entries[index]
                        ?? ({path: "", label: "", name: "", relative: "", shown: false})
                    readonly property bool current: entry.path === root.app.doc
                    objectName: "filterEntry"
                    width: list.width
                    height: Shared.Config.selectionRowHeight
                    padding: 0
                    hoverEnabled: true
                    Accessible.name: entry.label
                    Accessible.role: Accessible.CheckBox
                    Accessible.checkable: true
                    Accessible.checked: entry.shown
                    onClicked: root.app.toggleDisplayed(entry.path)

                    background: Shared.RowBackground {
                        selected: line.entry.shown
                        highlighted: line.hovered
                        selectionHover: true
                        border.width: line.visualFocus ? Shared.Config.borderWidth : 0
                        border.color: Shared.Config.textPrimary
                    }
                    contentItem: Item {
                        Shared.Caption {
                            objectName: "displayToggle"
                            x: Shared.Config.controlSpacing
                            width: Shared.Config.controlHeight
                            height: parent.height
                            horizontalAlignment: Text.AlignHCenter
                            font.pixelSize: Shared.Config.iconSize
                            text: line.entry.shown ? "\uea70" : "\ueae7"
                            color: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
                        }
                        Shared.Caption {
                            x: 2 * Shared.Config.controlSpacing + Shared.Config.controlHeight
                            height: parent.height
                            width: parent.width - x - Shared.Config.controlSpacing
                            text: line.entry.label
                            color: line.entry.shown ? Shared.Config.textPrimary : Shared.Config.textMuted
                        }
                    }
                    Shared.StatusTooltip {
                        visible: line.hovered
                        text: line.entry.relative
                    }
                }
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Shared.Config.splitter
            }

            Item {
                width: parent.width
                height: Shared.Config.controlHeight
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
    }
}
