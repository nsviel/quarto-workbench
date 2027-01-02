pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import "../../ui" as Shared

Shared.PopupActionButton {
    id: selector
    required property string selectedValue
    signal providerChosen(string provider)

    readonly property var providers: [
        {id: "claude", label: "Claude Code", icon: "󰓏"},
        {id: "codex", label: "Codex", icon: "󰘦"}
    ]
    readonly property var currentProvider: providers.find(provider => provider.id === selectedValue)

    Accessible.name: "Provider"
    compact: true
    quiet: true
    implicitWidth: chosen.implicitWidth + 2 * Shared.Config.controlSpacing
    buttonColor: providerMenu.opened ? Shared.Config.surfaceHover : "transparent"
    onClicked: providerMenu.visible ? providerMenu.close() : providerMenu.open()

    contentItem: RowLayout {
        id: chosen
        spacing: Shared.Config.compactSpacing

        Shared.Caption {
            text: selector.currentProvider?.icon ?? ""
            font.family: Shared.Config.iconFontFamily
            font.pixelSize: Shared.Config.iconSize
        }

        Shared.Caption {
            Layout.fillWidth: true
            text: selector.currentProvider?.label ?? ""
            font.bold: true
        }

        Shared.Caption {
            text: "\ueab4"
            font.family: Shared.Config.iconFontFamily
            color: Shared.Config.textSecondary
        }
    }

    Shared.ActionMenu {
        id: providerMenu
        parent: selector
        y: selector.height
        closePolicy: Controls.Popup.CloseOnEscape | Controls.Popup.CloseOnPressOutsideParent
        selectionMenu: true
        implicitWidth: preferredEntriesWidth
        entries: selector.providers.map(provider => ({
            text: provider.label,
            glyph: provider.id === selector.selectedValue ? "\ueab2" : " ",
            selected: provider.id === selector.selectedValue,
            run: () => selector.providerChosen(provider.id)
        }))
    }
}
