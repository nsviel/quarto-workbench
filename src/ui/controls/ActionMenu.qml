pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQml.Models
import ".." as Shared
import ".."

// Contextual menu of the panels. Entries are ActionMenuItem children, or `entries`:
// [{ text, glyph, shortcut, danger, selected, enabled, run }] and { separator: true }.
Menu {
    id: menu
    popupType: Popup.Item
    modal: false
    property var entries: []
    property bool selectionMenu: false

    implicitWidth: 200

    readonly property real preferredEntriesWidth: {
        let widest = 0;
        for (let index = 0; index < count; index++) {
            const item = itemAt(index);
            if (item)
                widest = Math.max(widest, item.implicitContentWidth + item.leftPadding + item.rightPadding);
        }
        return widest + leftPadding + rightPadding;
    }

    function openAt(anchor, x, y, alignRight = false) {
        const point = anchor.mapToItem(menu.parent, x, y);
        const left = alignRight ? point.x - implicitWidth : point.x;
        const top = point.y + implicitHeight > menu.parent.height ? point.y - implicitHeight : point.y;
        popup(Math.max(0, Math.min(left, menu.parent.width - implicitWidth)), Math.max(0, top));
    }
    dim: false
    padding: selectionMenu ? Shared.Config.controlSpacing : Shared.Config.borderWidth
    background: Rectangle {
        color: Shared.Config.surfaceRaised
        border.color: Shared.Config.border
        border.width: Shared.Config.borderWidth
        radius: Shared.Config.controlRadius
    }

    Binding {
        target: menu.contentItem
        property: "spacing"
        value: Shared.Config.compactSpacing
        when: menu.selectionMenu
    }

    Instantiator {
        model: menu.entries.length
        delegate: ActionMenuItem {
            required property int index
            readonly property var entry: menu.entries[index] ?? ({})
            text: entry.text ?? ""
            glyph: entry.glyph ?? ""
            shortcut: entry.shortcut ?? ""
            danger: entry.danger === true
            selectionRow: menu.selectionMenu
            selected: entry.selected === true
            separator: entry.separator === true
            enabled: !separator && entry.enabled !== false
            // Once the menu has given the focus back, so that the action may take it.
            onTriggered: Qt.callLater(entry.run)
        }
        onObjectAdded: (index, object) => menu.insertItem(index, object)
        onObjectRemoved: (index, object) => menu.removeItem(object)
    }
}
