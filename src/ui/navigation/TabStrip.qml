import QtQuick
import ".." as Shared

// Horizontally scrolling row of tabs. A middle click beside them asks for a new one.
Flickable {
    id: strip

    default property alias tabs: row.data
    signal newRequested()

    contentWidth: row.width
    contentHeight: height
    flickableDirection: Flickable.HorizontalFlick
    boundsBehavior: Flickable.StopAtBounds
    clip: true

    function tabItems() {
        return Array.from(row.children);
    }

    function reveal(item) {
        if (!item)
            return;
        if (item.x < contentX)
            contentX = item.x;
        else if (item.x + item.width > contentX + width)
            contentX = Math.min(item.x, item.x + item.width - width);
    }

    Item {
        x: row.width
        width: Math.max(0, strip.width - x)
        height: strip.height

        TapHandler {
            acceptedButtons: Qt.MiddleButton
            gesturePolicy: TapHandler.ReleaseWithinBounds
            onTapped: strip.newRequested()
        }
    }

    Row {
        id: row
        height: strip.height
    }
}
