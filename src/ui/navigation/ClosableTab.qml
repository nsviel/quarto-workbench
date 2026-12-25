import QtQuick
import ".." as Shared

// Tab of a session: closed by its button or a middle click, renamed in place when allowed.
Shared.PanelTab {
    id: tab

    property bool renamable: false
    // Held by the owner, so that only one tab of a strip is renamed at a time.
    property bool renaming: false
    property string renameLabel: "Tab title"
    signal closeRequested()
    signal renameStarted()
    signal renameFinished(bool save, string title)

    variant: Shared.PanelTab.Primary
    rightPadding: padding + closeButton.width + (renamable ? renameButton.width : 0)
    focusPolicy: Qt.TabFocus
    hoverEnabled: true

    onRenamingChanged: {
        if (!renaming)
            return;
        titleEditor.text = tab.text;
        titleEditor.forceActiveFocus();
        titleEditor.selectAll();
    }

    Shared.ThemeField {
        id: titleEditor
        anchors.left: parent.left
        anchors.leftMargin: tab.padding
        anchors.right: renameButton.left
        anchors.verticalCenter: parent.verticalCenter
        height: Shared.Config.controlHeight
        visible: tab.renaming
        Accessible.name: tab.renameLabel
        onAccepted: tab.renameFinished(true, text.trim())
        Keys.onEscapePressed: tab.renameFinished(false, "")
    }

    Shared.PopupActionButton {
        id: renameButton
        anchors.right: closeButton.left
        anchors.verticalCenter: parent.verticalCenter
        implicitHeight: Shared.Config.controlHeight
        visible: tab.renamable
        hoverEnabled: true
        opacity: tab.renaming || tab.hovered || hovered || down || visualFocus ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Shared.Config.feedbackDuration } }
        quiet: true
        hoverColor: Shared.Config.surfaceHover
        glyph: tab.renaming ? "󰄬" : "󰏫"
        Accessible.name: tab.renaming ? "Save " + tab.renameLabel.toLowerCase() : "Rename " + tab.text
        onClicked: {
            if (tab.renaming)
                tab.renameFinished(true, titleEditor.text.trim());
            else
                tab.renameStarted();
        }
    }

    Shared.PopupActionButton {
        id: closeButton
        anchors.right: parent.right
        anchors.rightMargin: tab.padding
        anchors.verticalCenter: parent.verticalCenter
        implicitHeight: Shared.Config.controlHeight
        quiet: true
        hoverColor: Shared.Config.surfaceHover
        glyph: "×"
        Accessible.name: "Close " + tab.text
        onClicked: tab.closeRequested()
    }

    TapHandler {
        acceptedButtons: Qt.MiddleButton
        onTapped: tab.closeRequested()
    }
}
