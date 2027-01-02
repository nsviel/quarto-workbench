import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ".." as Shared

ComboBox {
    id: choice
    required property real panelWidth
    required property string selectedValue
    property string loadingText: ""
    property real availableAbove: -1
    property Item popupViewport: null
    Layout.preferredHeight: Shared.Config.controlHeight
    Layout.preferredWidth: Math.min(choice.panelWidth * 0.4,
        Math.max(3 * Shared.Config.controlHeight, modelLabel.implicitWidth + leftPadding + rightPadding))
    textRole: "label"
    valueRole: "id"
    currentIndex: model.findIndex(row => row.id === selectedValue)
    displayText: loadingText || (currentIndex < 0 ? selectedValue : currentText)
    font.family: Shared.Config.fontFamily
    font.pixelSize: Shared.Config.popupFontCaption
    palette.base: Shared.Config.surface
    palette.text: Shared.Config.text
    leftPadding: 0
    rightPadding: indicator.implicitWidth + Shared.Config.compactSpacing
    background: null
    contentItem: Shared.PreferenceChoiceLabel {
        id: modelLabel
        font: choice.font
        text: choice.displayText
        dotColor: choice.model[choice.currentIndex]?.color ?? ""
        color: choice.hovered || choice.activeFocus
            ? Shared.Config.textPrimary : Shared.Config.textSecondary
    }
    indicator: Text {
        x: choice.width - width
        y: (choice.height - height) / 2
        text: "⌄"
        color: Shared.Config.textMuted
        font: choice.font
    }
    delegate: ItemDelegate {
        id: modelOption
        required property int index
        required property var modelData
        width: choice.popup.availableWidth
        height: Shared.Config.controlHeight
        enabled: modelData.enabled !== false
        highlighted: choice.highlightedIndex === index
        contentItem: Shared.PreferenceChoiceLabel {
            font: choice.font
            text: modelOption.modelData.label
            dotColor: modelOption.modelData.color ?? ""
            color: Shared.Config.textPrimary
        }
        background: Rectangle {
            color: modelOption.highlighted ? Shared.Config.surfaceHover : Shared.Config.surface
        }
    }
    popup: Popup {
        id: menu

        property point anchorPosition
        readonly property real above: Math.max(0, anchorPosition.y)
        readonly property real below: choice.popupViewport
            ? Math.max(0, choice.popupViewport.height - anchorPosition.y - choice.height) : 0
        readonly property real menuHeight: Math.min(choice.count, 8) * Shared.Config.controlHeight
            + topPadding + bottomPadding
        readonly property bool opensBelow: below >= menuHeight || below >= above

        parent: choice.popupViewport ?? choice
        onAboutToShow: anchorPosition = choice.mapToItem(parent, 0, 0)

        x: choice.popupViewport
            ? Math.max(0, Math.min(anchorPosition.x, parent.width - width))
            : choice.availableAbove < 0 ? 0 : Math.min(0, choice.panelWidth - choice.x - width)
        y: choice.popupViewport
            ? opensBelow ? anchorPosition.y + choice.height : anchorPosition.y - height
            : choice.availableAbove < 0 ? choice.height : -height
        width: Math.min((choice.popupViewport?.width ?? choice.panelWidth) - Shared.Config.controlSpacing,
            Math.max(choice.width, 9 * Shared.Config.controlHeight))
        padding: Shared.Config.borderWidth
        implicitHeight: choice.popupViewport
            ? Math.min(menuHeight, opensBelow ? below : above)
            : Math.min(Math.min(contentItem.implicitHeight, 8 * Shared.Config.controlHeight)
                + topPadding + bottomPadding, choice.availableAbove < 0 ? Infinity : choice.availableAbove)
        contentItem: ListView {
            clip: true
            implicitHeight: contentHeight
            model: choice.popup.visible ? choice.delegateModel : null
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        }
        background: Rectangle {
            color: Shared.Config.surface
            border.color: Shared.Config.border
            border.width: Shared.Config.borderWidth
        }
    }
}
