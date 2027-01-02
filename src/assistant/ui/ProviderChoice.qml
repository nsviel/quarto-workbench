pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../ui" as Shared

// Adapted from the provider selector in Organide's ProviderUsage.qml.
Shared.PreferenceChoice {
    id: selector
    Accessible.name: "Provider"
    Layout.preferredWidth: providerLabel.implicitWidth + leftPadding + rightPadding
    leftPadding: Shared.Config.compactSpacing
    model: [
        {id: "claude", label: "Claude Code", icon: "󰓏"},
        {id: "codex", label: "Codex", icon: "󰘦"}
    ]

    background: Rectangle {
        radius: Shared.Config.controlRadius
        color: selector.hovered || selector.visualFocus || selector.popup.visible
            ? Shared.Config.surfaceHover : "transparent"
        Behavior on color { ColorAnimation { duration: Shared.Config.feedbackDuration } }
    }

    contentItem: Row {
        id: providerLabel
        spacing: Shared.Config.controlSpacing

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: selector.model[selector.currentIndex]?.icon ?? ""
            font.family: Shared.Config.iconFontFamily
            font.pixelSize: Shared.Config.iconSize
            color: Shared.Config.textPrimary
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: selector.displayText
            font: selector.font
            color: Shared.Config.textPrimary
            textFormat: Text.PlainText
        }
    }
}
