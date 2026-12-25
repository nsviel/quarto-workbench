import QtQuick
import Quickshell
import QtQuick.Controls
import ".." as Shared

TabBar {
    id: bar
    property int variant: Shared.PanelTab.Primary

    spacing: variant === Shared.PanelTab.Secondary ? Shared.Config.compactSpacing : 0
    padding: 0
    Rectangle {
        id: underline
        readonly property Item selectedTab: bar.currentItem
        z: 2
        visible: bar.variant === Shared.PanelTab.Primary && selectedTab !== null
        x: {
            positionWatcher.transform;
            return selectedTab ? selectedTab.mapToItem(bar, 0, 0).x : 0;
        }
        TransformWatcher {
            id: positionWatcher
            a: underline.selectedTab
            b: bar
        }
        y: bar.height - height
        width: selectedTab ? selectedTab.width : 0
        height: Shared.Config.tabUnderline
        color: Shared.Config.textPrimary
        Behavior on x {
            NumberAnimation { duration: Shared.Config.tabMotionDuration; easing.type: Shared.Config.spatialEasing }
        }
        Behavior on width {
            NumberAnimation { duration: Shared.Config.tabMotionDuration; easing.type: Shared.Config.spatialEasing }
        }
    }

    background: Item {
        Shared.Separator {
            visible: bar.variant === Shared.PanelTab.Primary
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
        }
    }
}
