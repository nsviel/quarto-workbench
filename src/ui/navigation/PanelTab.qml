pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import ".." as Shared

TabButton {
    id: tab
    enum Variant { Primary, Secondary }

    required property string glyph
    property int variant: (TabBar.tabBar as Shared.PanelTabBar)?.variant ?? Shared.PanelTab.Primary
    readonly property bool secondary: variant === Shared.PanelTab.Secondary
    property bool selected: checked
    property string statusText: ""
    property Component trailingContent
    property color statusColor: Shared.Config.stateNeutral
    implicitWidth: tabIcon.implicitWidth + tabLabel.implicitWidth + leftPadding + rightPadding
        + Shared.Config.compactSpacing + trailing.widthWithSpacing + (statusText.length > 0 ? Shared.Config.statusDotSize + Shared.Config.compactSpacing : 0)
    implicitHeight: secondary ? Shared.Config.secondaryTabHeight : Shared.Config.tabHeight
    padding: Shared.Config.compactSpacing
    Accessible.description: statusText

    contentItem: Item {
        Row {
            id: tabContents
            anchors.centerIn: parent
            spacing: Shared.Config.compactSpacing

            Text {
                id: tabIcon
                anchors.verticalCenter: parent.verticalCenter
                text: tab.glyph
                color: tabLabel.color
                font.family: Shared.Config.fontFamily
                font.pixelSize: tab.secondary ? Shared.Config.secondaryTabFontSize : Shared.Config.popupFontTitle
            }

            Text {
                id: tabLabel
                anchors.verticalCenter: parent.verticalCenter
                text: tab.text
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: tab.selected ? Shared.Config.textPrimary : Shared.Config.textSecondary
                font.family: Shared.Config.fontFamily
                font.pixelSize: tab.secondary ? Shared.Config.secondaryTabFontSize : Shared.Config.popupFontBody
                width: Math.max(0, Math.min(implicitWidth,
                    tab.availableWidth - tabIcon.width - tabContents.spacing
                        - trailing.widthWithSpacing - (statusDot.visible ? statusDot.width + tabContents.spacing : 0)))
            }

            Loader {
                id: trailing
                anchors.verticalCenter: parent.verticalCenter
                active: tab.trailingContent !== null
                visible: active
                sourceComponent: tab.trailingContent
                readonly property real widthWithSpacing: active ? width + tabContents.spacing : 0
            }

            Rectangle {
                id: statusDot
                anchors.verticalCenter: parent.verticalCenter
                visible: tab.statusText.length > 0
                width: Shared.Config.statusDotSize
                height: width
                color: tab.statusColor
            }
        }
    }

    background: Rectangle {
        radius: tab.secondary ? Shared.Config.secondaryTabRadius : Shared.Config.controlRadius
        border.width: tab.secondary && tab.selected && tab.visualFocus ? Shared.Config.borderWidth : 0
        border.color: Shared.Config.textSecondary
        color: tab.secondary && tab.selected ? Shared.Config.secondaryTabSelection
            : tab.hovered || tab.visualFocus ? Shared.Config.surfaceHover : "transparent"

        Behavior on color {
            ColorAnimation { duration: Shared.Config.feedbackDuration; easing.type: Shared.Config.effectsEasing }
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: Shared.Config.tabUnderline
            visible: !tab.secondary && tab.selected && !(TabBar.tabBar instanceof Shared.PanelTabBar)
            color: Shared.Config.textPrimary
        }
    }

    Shared.StatusTooltip {
        visible: (tab.hovered || tab.visualFocus) && tab.statusText.length > 0
        text: tab.statusText
    }
}
