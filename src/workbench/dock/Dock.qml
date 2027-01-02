pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../ui" as Shared

// The dock hosts assistants in both layouts and terminals in Editor.
// Changing the visible tab or layout keeps conversations and processes running.
Item {
    id: root

    required property var app
    required property var backend
    required property var service       // AIService shared by the assistant sessions
    required property Item overlay
    // Height of the body while folded, so that hidden sessions keep a usable size.
    property real foldedHeight: 300

    property bool overviewOpen: app.overviewAssistantOpen
    readonly property bool assistantOnly: app.overview
    readonly property bool open: assistantOnly ? overviewOpen : app.dockOpen
    readonly property string kind: assistantOnly ? "assistant" : app.dockKind
    readonly property real headerHeight: header.height
    readonly property var terminals: terminalLoader.item?.service ?? null
    readonly property var terminalSessions: terminals?.sessions ?? []
    property int assistant: 1
    property int created: 1
    property var renaming: null

    function panel(key) {
        for (let i = 0; i < panels.count; ++i)
            if (panels.itemAt(i)?.key === key)
                return panels.itemAt(i);
        return null;
    }

    function revealActive() {
        for (const item of strip.tabItems())
            if (item.selected)
                strip.reveal(item);
    }

    function focusActive() {
        if (!open)
            return;
        if (kind === "assistant")
            panel(assistant)?.focusPrompt();
        else if (kind === "terminal")
            terminals?.selected?.focusTerminal();
    }

    function show(kind, key) {
        if (kind === "terminal" && assistantOnly)
            app.overview = false;
        if (!assistantOnly)
            app.dockKind = kind;
        if (kind === "assistant" && key !== undefined)
            assistant = key;
        else if (kind === "terminal" && key)
            terminals.select(key);
        app.showDock();
        ensure();
        Qt.callLater(focusActive);
    }

    function newAssistant() {
        created += 1;
        assistants.append({key: created});
        show("assistant", created);
    }

    function closeAssistant(key) {
        const item = panel(key);
        if (item)
            service.cancel(item);
        for (let i = 0; i < assistants.count; ++i) {
            if (assistants.get(i).key !== key)
                continue;
            assistants.remove(i);
            if (assistant === key && assistants.count)
                assistant = assistants.get(Math.min(i, assistants.count - 1)).key;
            break;
        }
        if (!assistants.count && app.dockKind === "assistant" && terminalSessions.length)
            app.dockKind = "terminal";
    }

    function newTerminal() {
        terminalLoader.active = true;
        terminalLoader.item?.create();
        show("terminal");
    }

    // A terminal tab for the provider's own sign-in command. Left without a session, as without the
    // terminal backend, the sign-in reports that it did not complete.
    function signIn(provider) {
        terminalLoader.active = true;
        const session = terminalLoader.item?.signIn(provider);
        if (!session)
            return;
        service.login.attachTerminal(provider, session);
        show("terminal", session);
    }

    Connections {
        target: root.service.login
        function onTerminalRequested(provider) { root.signIn(provider); }
    }

    // The restored tab needs its session: a shell is started again, a conversation is empty.
    function ensure() {
        if (app.restored && app.dockKind === "terminal" && terminalSessions.length === 0) {
            terminalLoader.active = true;
            terminalLoader.item?.create();
        }
    }

    Connections {
        target: root.app
        function onRestoredChanged() { root.ensure(); }
    }

    ListModel {
        id: assistants
        ListElement { key: 1 }
    }

    Item {
        id: header
        width: parent.width
        height: Shared.Config.tabHeight

        Shared.Separator {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
        }

        RowLayout {
            anchors.fill: parent
            spacing: Shared.Config.compactSpacing

            Shared.TabStrip {
                id: strip
                Layout.fillWidth: true
                Layout.fillHeight: true
                onNewRequested: root.assistantOnly ? root.newAssistant() : root.newTerminal()
                onWidthChanged: Qt.callLater(root.revealActive)

                Repeater {
                    model: assistants
                    delegate: Shared.ClosableTab {
                        id: assistantTab
                        required property int key
                        readonly property var session: root.panel(key)
                        glyph: "󰚩"
                        text: "Assistant " + key
                        height: strip.height
                        selected: root.kind === "assistant" && root.assistant === key
                        statusText: session?.waiting ? "Waiting for an answer" : ""
                        statusColor: Shared.Config.stateWarning
                        onClicked: root.show("assistant", key)
                        onSelectedChanged: if (selected) Qt.callLater(strip.reveal, assistantTab)
                        // Also once the row has placed a new tab, and when the column narrows.
                        onXChanged: if (selected) Qt.callLater(strip.reveal, assistantTab)
                        onWidthChanged: if (selected) Qt.callLater(strip.reveal, assistantTab)
                        onCloseRequested: root.closeAssistant(key)
                    }
                }

                Repeater {
                    model: root.assistantOnly ? [] : root.terminalSessions
                    delegate: Shared.ClosableTab {
                        id: terminalTab
                        required property var modelData
                        glyph: "󰆍"
                        text: modelData.title
                        height: strip.height
                        selected: root.kind === "terminal" && root.terminals.selected === modelData
                        statusText: modelData.finished ? "Session ended" : ""
                        renamable: true
                        renaming: root.renaming === modelData
                        renameLabel: "Terminal title"
                        width: renaming ? Math.max(implicitWidth, 168) : implicitWidth
                        onClicked: {
                            root.renaming = null;
                            root.show("terminal", modelData);
                        }
                        onSelectedChanged: if (selected) Qt.callLater(strip.reveal, terminalTab)
                        // Also once the row has placed a new tab, and when the column narrows.
                        onXChanged: if (selected) Qt.callLater(strip.reveal, terminalTab)
                        onWidthChanged: if (selected) Qt.callLater(strip.reveal, terminalTab)
                        onRenameStarted: root.renaming = modelData
                        onRenameFinished: (save, title) => {
                            if (save)
                                modelData.customTitle = title;
                            root.renaming = null;
                            root.terminals.selected?.focusTerminal();
                        }
                        onCloseRequested: root.terminals.close(modelData)
                    }
                }

            }

            // Outside the strip: the new session stays reachable with many sessions.
            Shared.PopupActionButton {
                id: addButton
                quiet: true
                hoverColor: Shared.Config.surfaceHover
                glyph: "+"
                Accessible.name: "New session"
                tooltip: root.assistantOnly ? "New assistant" : "New assistant or terminal"
                onClicked: root.assistantOnly ? root.newAssistant() : menu.openAt(addButton, 0, addButton.height)
            }

            Shared.ExpandButton {
                objectName: "maximizeDock"
                visible: !root.assistantOnly
                expanded: root.app.dockMaximized
                hoverColor: Shared.Config.surfaceHover
                onClicked: root.app.maximizePane("dock")
            }

            Shared.PopupActionButton {
                iconOnly: true
                quiet: true
                implicitHeight: Shared.Config.controlHeight
                hoverColor: Shared.Config.surfaceHover
                glyph: root.open ? "󰅀" : "󰅃"
                tooltip: (root.assistantOnly ? "Hide Assistant" : root.open ? "Fold" : "Unfold") + " (Ctrl+`)"
                onClicked: root.app.toggleDock()
            }
        }
    }

    Shared.ActionMenu {
        id: menu
        parent: root.overlay
        entries: [
            {text: "New assistant", glyph: "󰚩", run: () => root.newAssistant()},
            {text: "New terminal", glyph: "󰆍", run: () => root.newTerminal()}
        ]
    }

    Item {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: header.bottom
        height: root.open ? Math.max(0, root.height - header.height) : root.foldedHeight
        visible: root.open
        clip: true

        Repeater {
            id: panels
            model: assistants
            delegate: WorkbenchAssistant {
                required property int key
                anchors.fill: parent
                visible: root.kind === "assistant" && root.assistant === key
                service: root.service
                app: root.app
            }
        }

        Loader {
            id: terminalLoader
            anchors.fill: parent
            anchors.margins: Shared.Config.compactSpacing
            visible: root.kind === "terminal"
            active: false
            source: "TerminalHost.qml"
            onLoaded: item.directory = Qt.binding(() => root.app.documentFolder())
        }
        Connections {
            target: terminalLoader.item
            ignoreUnknownSignals: true
            function onEmptied() {
                if (root.app.dockKind === "terminal")
                    root.app.dockKind = "assistant";
            }
        }
        Shared.Caption {
            anchors.centerIn: parent
            visible: root.kind === "terminal" && terminalLoader.status === Loader.Error
            text: "The terminal backend is not available. Run ./install to build it."
            color: Shared.Config.textSecondary
        }

        Shared.Caption {
            anchors.centerIn: parent
            visible: root.kind === "assistant" && !assistants.count
            text: "No session: + opens one."
            color: Shared.Config.textSecondary
        }
    }
}
