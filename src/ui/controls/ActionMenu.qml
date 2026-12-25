pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQml.Models
import ".." as Shared
import ".."

// Contextual menu of the panels. Entries are ActionMenuItem children, or `entries`:
// [{ text, glyph, shortcut, danger, run }] and { separator: true }.
Menu {
    id: menu
    popupType: Popup.Item
    modal: false
    property var entries: []
    implicitWidth: 200

    function openAt(anchor, x, y, alignRight = false) {
        const point = anchor.mapToItem(menu.parent, x, y);
        const left = alignRight ? point.x - implicitWidth : point.x;
        const top = point.y + implicitHeight > menu.parent.height ? point.y - implicitHeight : point.y;
        popup(Math.max(0, Math.min(left, menu.parent.width - implicitWidth)), Math.max(0, top));
    }
    dim: false
    padding: Shared.Config.borderWidth
    background: Rectangle {
        color: Shared.Config.surfaceRaised
        border.color: Shared.Config.border
        border.width: Shared.Config.borderWidth
        radius: Shared.Config.controlRadius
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
            separator: entry.separator === true
            enabled: !separator
            // Once the menu has given the focus back, so that the action may take it.
            onTriggered: Qt.callLater(entry.run)
        }
        onObjectAdded: (index, object) => menu.insertItem(index, object)
        onObjectRemoved: (index, object) => menu.removeItem(object)
    }
}
