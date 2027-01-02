pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared

// One slide of the Overview: its picture, and what is said of it over the picture. The view places
// it, and decides whether pictures are wanted at all.
Rectangle {
    id: root

    required property var pane
    property int at: -1                 // the row of the pane it shows
    property bool pictured: true        // room for a picture
    property bool onScreen: true        // else none is loaded
    property color ground: Shared.Config.surfaceRaised
    readonly property var app: pane.app
    readonly property var row: pane.rows[at] ?? null
    readonly property var images: row?.slide ? pane.backend.thumbs[row.doc]?.[row.slide.hash] ?? [] : []
    // Timeline admits sources progressively; the Contact Sheet loads directly as before.
    property var thumbnailScheduler: null
    property string admittedThumbnail: ""
    readonly property string thumbnailFile: onScreen && images.length ? "file://" + images[0] : ""
    readonly property bool needsThumbnail: pictured && thumbnailFile !== ""
        && admittedThumbnail !== thumbnailFile
    onThumbnailFileChanged: if (thumbnailScheduler && admittedThumbnail !== thumbnailFile)
        admittedThumbnail = "";
    onNeedsThumbnailChanged: thumbnailScheduler?.queueThumbnail(root)
    Component.onCompleted: thumbnailScheduler?.queueThumbnail(root)
    Component.onDestruction: thumbnailScheduler?.forgetThumbnail(root)

    readonly property bool selected: pane.isSelected(row)
    // Carried along by a selected section or block.
    readonly property bool covered: !selected && !!row && row.doc === app.doc && pane.covered[row.id] === true
    property bool highlightCovered: covered
    readonly property bool cut: !!row && row.doc === app.clipboard?.doc && app.cutIds.includes(row.id)

    color: ground
    border.width: selected || highlightCovered ? 2 : 1
    border.color: selected ? Shared.Config.accent : highlightCovered ? Shared.Config.accentHover
        : pane.hoverIndex === at ? Shared.Config.textMuted : Shared.Config.border
    opacity: cut ? 0.45 : row?.node?.hidden ? 0.4 : 1

    Image {
        objectName: "thumbnail"
        visible: root.pictured
        anchors.fill: parent
        anchors.margins: root.border.width
        source: root.thumbnailScheduler ? root.admittedThumbnail : root.pictured ? root.thumbnailFile : ""
        asynchronous: true
        fillMode: Image.PreserveAspectFit
        sourceSize.width: 480
        onStatusChanged: {
            if (status === Image.Ready && implicitHeight > 0 && root.row)
                root.pane.shaped(root.row.doc, implicitWidth / implicitHeight);
            root.thumbnailScheduler?.thumbnailStatus(root, status);
        }
    }
    Shared.Caption {
        anchors.centerIn: parent
        visible: root.pictured && (!root.images.length || (root.thumbnailScheduler !== null
            && root.needsThumbnail))
        text: "…"
        color: Shared.Config.textMuted
    }
    Rectangle {
        visible: root.pictured && root.images.length > 1
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: several.implicitWidth + 6
        height: several.implicitHeight
        color: Shared.Config.surface
        Shared.Caption {
            id: several
            x: 3
            text: "×" + root.images.length
            font.pixelSize: Shared.Config.popupFontMini
        }
    }
    // Too small for a frame to be seen, the selection fills the slide.
    Rectangle {
        visible: !root.pictured && (root.selected || root.highlightCovered)
        anchors.fill: parent
        color: root.selected ? Shared.Config.accent : Shared.Config.accentHover
    }
    DragSourceVeil {
        visible: root.pane.dragVeil(root.row, root.covered)
    }
}
