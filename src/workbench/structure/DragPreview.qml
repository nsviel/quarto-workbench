pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import "../../ui" as Shared

// Like Organide's reference preview, this overlay paints independently of the mouse grab.
Item {
    id: root

    required property Item pane
    property var snapshot: null
    property bool pending: false
    property int generation: 0
    property size pictureSize: Qt.size(0, 0)
    property alias visual: card
    property alias label: caption.text
    readonly property bool multiple: pane.dragIds.length > 1

    function capture(item) {
        if (!item || item.width <= 0 || item.height <= 0)
            return;
        const ticket = ++generation;
        const limit = multiple ? 220 : Math.max(220, width - 32);
        const scale = Math.min(1, limit / item.width, (multiple ? 110 : 360) / item.height);
        pictureSize = Qt.size(Math.max(1, Math.round(item.width * scale)),
            Math.max(1, Math.round(item.height * scale)));
        // Freeze one rendered delegate, including its already admitted thumbnail. A recycled
        // delegate or a late callback after cancellation cannot change the preview.
        pending = item.grabToImage(result => {
            if (ticket === generation && pane.dragging) {
                snapshot = result;
                pending = false;
            }
        }, pictureSize);
    }

    function clear() {
        generation++;
        snapshot = null;
        pending = false;
    }

    parent: pane.Overlay.overlay ?? pane.Window.window?.contentItem ?? pane
    anchors.fill: parent
    enabled: false
    visible: pane.visible && pane.dragging
    z: 1100

    Column {
        id: card
        objectName: "dragPreview"
        readonly property point hotspot: root.pane.mapToItem(root, root.pane.pointer.x, root.pane.pointer.y)
        x: hotspot.x + 14 + width <= root.width ? hotspot.x + 14 : Math.max(0, hotspot.x - width - 14)
        y: hotspot.y + 16 + height <= root.height ? hotspot.y + 16 : Math.max(0, hotspot.y - height - 16)
        opacity: 0.75
        spacing: 4

        Image {
            objectName: "dragPicture"
            visible: status === Image.Ready
            width: visible ? root.pictureSize.width : 0
            height: visible ? root.pictureSize.height : 0
            source: root.snapshot?.url ?? ""
            cache: false
        }

        Rectangle {
            width: Math.min(caption.implicitWidth + 16, Math.max(0, root.width - 32))
            height: 24
            color: Shared.Config.surfaceControl
            border.color: root.pane.dropProblem ? Shared.Config.danger : Shared.Config.accent

            Shared.Caption {
                id: caption
                anchors.centerIn: parent
                width: Math.max(0, parent.width - 16)
                elide: Text.ElideRight
                text: root.pane.dropProblem || (root.pane.dragCopy ? "Copy " : "Move ") + root.pane.dragIds.length
                    + (root.pane.dragIds.length === 1 ? " item" : " items")
                    + (root.pane.dropDoc ? " to " + root.pane.app.documentLabel(root.pane.dropDoc) : "")
                    + (root.pane.dragCopy ? "" : " · Ctrl to copy")
                color: root.pane.dropProblem ? Shared.Config.danger : Shared.Config.textPrimary
            }
        }
    }
}
