pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../core/files"
import "../../core/ui" as Shared
import "../../core/ui/FileTypes.js" as Types

// Presentation of a FileNavigation. It only knows the FileProvider contract: whatever the
// provider does not announce is not shown.
FocusScope {
    id: browser

    required property FileNavigation navigation
    readonly property FileProvider provider: navigation.provider
    readonly property FileJobs jobs: provider.jobs
    readonly property var selection: navigation.selection
    readonly property string problem: navigation.error || (jobs?.error ?? "")
    readonly property string information: provider.loading && navigation.visible.length ? "Loading…"
        : jobs?.notice || provider.notice
    property string prompt: ""          // "" | "folder" | "rename" | "file" (typed in the list)
    property string renameId: ""
    property var typed: null            // { target, text } of the typed path not answered yet.
    property bool filtering: false      // The filter field is open; a filter always shows it.
    property Component trailing: null   // Controls of the host, at the end of the toolbar.
    property ContextActions contextActions: ContextActions {}
    property bool editableFavorites: true   // Off where a change would not be stored.

    readonly property alias dragSource: carrier
    readonly property alias contextMenu: menu
    readonly property int entryIconSize: 18     // Places and rows.

    signal closeRequested()

    focus: true

    function focusList() { list.forceActiveFocus(); }
    function copySelection(cut) {
        if (provider.canCopy && selection.length && (!cut || provider.canRename))
            provider.copy(navigation.selectedIds(), cut);
    }
    function paste() {
        if (provider.canPaste)
            provider.paste();
    }
    function trashSelection() {
        if (provider.canTrash && selection.length)
            provider.trash(navigation.selectedIds());
    }
    function downloadSelection() {
        if (provider.canDownload && selection.length)
            provider.download(navigation.selectedIds());
    }
    function askName(kind) {
        if (kind === "folder" ? !provider.canCreateFolder : kind === "file" ? !provider.canCreateFile
                : !provider.canRename || selection.length !== 1)
            return;
        if (kind === "file") {
            prompt = kind;
            fileField.text = "";
            fileField.forceActiveFocus();
            return;
        }
        renameId = kind === "rename" ? selection[0].id : "";
        nameField.text = kind === "rename" ? selection[0].name : "";
        prompt = kind;
        nameField.forceActiveFocus();
        const dot = nameField.text.lastIndexOf(".");
        nameField.select(0, kind === "rename" && !selection[0].dir && dot > 0 ? dot : nameField.length);
    }
    function answerName() {
        if (prompt === "folder")
            provider.createFolder(nameField.text);
        else if (prompt === "file" && fileField.text !== "")
            provider.createFile(fileField.text);
        else if (prompt === "rename")
            provider.rename(renameId, nameField.text);
        cancelPrompt();
    }
    function cancelPrompt() {
        prompt = "";
        focusList();
    }
    // Entries of the contextual menu, for the empty area or for the selection. Only what the
    // provider announces is listed.
    function menuActions(onEntry) {
        const entry = (text, glyph, run, more) => Object.assign({ text: text, glyph: glyph, run: run }, more);
        const one = selection.length === 1 ? selection[0] : null;
        const enterable = one !== null && (one.dir || one.container === true) && one.link !== "broken";
        const openable = provider.canOpen && selection.length > 0
            && selection.every(item => !item.dir && !item.container && item.link !== "broken");
        const added = contextActions.offered(provider, onEntry ? selection : []);
        const extra = group => added.filter(action => action.group === group)
            .map(action => entry(action.text, action.glyph, action.run));
        const groups = !onEntry ? [[
            provider.canCreateFolder && entry("New folder", "󰉗", () => askName("folder")),
            provider.canCreateFile && entry("New file", "󰝒", () => askName("file"))
        ], [
            provider.canPaste && entry("Paste", "󰆒", () => paste(), { shortcut: "Ctrl+V" }),
            ...extra("clipboard")
        ], [
            ...extra("open"),
            entry("Refresh", "󰑐", () => provider.refresh())
        ]] : [[
            (enterable || openable) && entry("Open", "󰝰", () => navigation.activate(navigation.current)),
            ...extra("open"),
            provider.canDownload && entry("Download", "󰇚", () => downloadSelection())
        ], [
            provider.canCopy && entry("Copy", "󰆏", () => copySelection(false)),
            provider.canCopy && provider.canRename && entry("Cut", "󰆐", () => copySelection(true)),
            provider.canRename && one !== null && entry("Rename", "󰏫", () => askName("rename")),
            ...extra("clipboard")
        ], [
            provider.canTrash && entry("Trash", "󰩺", () => trashSelection(), { danger: true })
        ]];
        const result = [];
        for (const group of groups.map(items => items.filter(Boolean)).filter(items => items.length))
            result.push(...(result.length ? [{ separator: true }] : []), ...group);
        return result;
    }
    // Right click on the row `index`, or below the rows with -1.
    function openMenu(anchor, x, y, index) {
        cancelPrompt();
        if (index < 0)
            navigation.clearSelection();
        else if (!selection.includes(navigation.visible[index]))
            navigation.select(index, false, false);
        else
            navigation.current = index;
        menu.entries = menuActions(index >= 0);
        if (menu.entries.length)
            menu.openAt(anchor, x, y);
    }
    function editPath() { breadcrumb.edit(); }
    function openFilter() {
        filtering = true;
        filterField.forceActiveFocus();
    }
    function closeFilter() {
        filtering = false;
        navigation.filter = "";
        focusList();
    }
    function openTyped(text) {
        const target = provider.resolve(text);
        typed = { target: target, text: text };
        navigation.go(target);
    }
    function open(location) {
        typed = null;
        navigation.go(location);
        focusList();
    }
    function leave() {
        if (provider.cancellable) {
            typed = null;
            navigation.cancel();
        }
        else if (prompt !== "")
            cancelPrompt();
        else if (filterField.visible)
            closeFilter();
        else if (selection.length)
            navigation.clearSelection();
        else
            closeRequested();
    }

    // Keys of the file list. Returns whether the key was used.
    function handleKey(key, modifiers, text) {
        const ctrl = (modifiers & Qt.ControlModifier) !== 0;
        const shift = (modifiers & Qt.ShiftModifier) !== 0;
        const alt = (modifiers & Qt.AltModifier) !== 0;
        const page = Math.max(1, Math.floor(list.height / list.rowHeight) - 1);
        if (alt) {
            if (key === Qt.Key_Left) navigation.goBack();
            else if (key === Qt.Key_Right) navigation.goForward();
            else if (key === Qt.Key_Up) navigation.up();
            else return false;
        } else if (key === Qt.Key_Up) navigation.move(-1, shift, ctrl);
        else if (key === Qt.Key_Down) navigation.move(1, shift, ctrl);
        else if (key === Qt.Key_PageUp) navigation.move(-page, shift, ctrl);
        else if (key === Qt.Key_PageDown) navigation.move(page, shift, ctrl);
        else if (key === Qt.Key_Home) navigation.move(-navigation.visible.length, shift, ctrl);
        else if (key === Qt.Key_End) navigation.move(navigation.visible.length, shift, ctrl);
        else if (key === Qt.Key_Return || key === Qt.Key_Enter) navigation.activate(navigation.current);
        else if (key === Qt.Key_Backspace) navigation.up();
        else if (key === Qt.Key_Escape) leave();
        else if (key === Qt.Key_Delete) trashSelection();
        else if (key === Qt.Key_F2) askName("rename");
        else if (key === Qt.Key_F5) provider.refresh();
        else if (ctrl && key === Qt.Key_Space) navigation.select(navigation.current, false, true);
        else if (ctrl && key === Qt.Key_A) navigation.selectAll();
        else if (ctrl && key === Qt.Key_C) copySelection(false);
        else if (ctrl && key === Qt.Key_X) copySelection(true);
        else if (ctrl && key === Qt.Key_V) paste();
        else if (ctrl && key === Qt.Key_D) downloadSelection();
        else if (ctrl && key === Qt.Key_H) navigation.toggleHidden();
        else if (ctrl && key === Qt.Key_L) editPath();
        else if (ctrl && key === Qt.Key_F) openFilter();
        else if (ctrl && shift && key === Qt.Key_N) askName("folder");
        else if (!ctrl && text.length === 1 && text > " ") {
            // Typing in the list starts filtering.
            openFilter();
            navigation.filter += text;
        } else return false;
        return true;
    }

    function formatSize(entry) {
        return entry.dir || entry.link === "broken" || entry.size < 0 ? "" : Types.formatSize(entry.size);
    }

    // Ctrl+L also works from the toolbar and the filter.
    Keys.onPressed: event => {
        if (event.key === Qt.Key_L && (event.modifiers & Qt.ControlModifier)) {
            editPath();
            event.accepted = true;
        }
    }
    Connections {
        target: browser.provider
        function onArrived(location) { browser.typed = null; }
        // A menu or a name being typed belongs to the folder it was opened in.
        function onLocationChanged() {
            menu.close();
            browser.prompt = "";
            browser.filtering = false;
        }
        // A mistyped path comes back to be corrected, unless the user has moved on.
        function onFailed(location, message) {
            if (browser.typed?.target !== location)
                return;
            const text = browser.typed.text;
            browser.typed = null;
            if (list.activeFocus)
                breadcrumb.edit(text);
        }
    }

    component Label: Text {
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Shared.Config.text
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
        verticalAlignment: Text.AlignVCenter
    }
    component Action: Shared.PopupActionButton {
        quiet: true
        implicitHeight: Shared.Config.controlHeight
    }
    component SortHeader: Label {
        id: column
        required property string key
        required property string title
        text: title + (browser.navigation.sortKey === key
            ? browser.navigation.sortReversed ? " 󰁆" : " 󰁞" : "")
        color: Shared.Config.textSecondary
        MouseArea {
            anchors.fill: parent
            onClicked: browser.navigation.sortBy(column.key)
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Shared.Config.compactSpacing

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing

            Action {
                glyph: "󰁍"
                tooltip: "Back"
                enabled: browser.navigation.back.length > 0
                onClicked: browser.navigation.goBack()
            }
            Action {
                glyph: "󰁔"
                tooltip: "Forward"
                enabled: browser.navigation.forward.length > 0
                onClicked: browser.navigation.goForward()
            }
            Action {
                glyph: "󰁝"
                tooltip: "Parent folder"
                onClicked: browser.navigation.up()
            }
            Shared.FileBreadcrumb {
                id: breadcrumb
                Layout.fillWidth: true
                segments: browser.provider.trail(browser.provider.location)
                path: browser.provider.displayPath(browser.provider.location)
                onActivated: location => browser.open(location)
                onAccepted: text => browser.openTyped(text)
                onDismissed: browser.focusList()
            }
            Shared.ThemeField {
                id: filterField
                visible: browser.filtering || browser.navigation.filter !== ""
                Layout.preferredWidth: 160
                implicitHeight: Shared.Config.controlHeight
                placeholderText: "Filter"
                text: browser.navigation.filter
                onTextEdited: browser.navigation.filter = text
                Keys.onEscapePressed: browser.closeFilter()
                Keys.onPressed: event => {
                    if ([Qt.Key_Up, Qt.Key_Down, Qt.Key_Return, Qt.Key_Enter].includes(event.key)) {
                        browser.focusList();
                        event.accepted = browser.handleKey(event.key, event.modifiers, "");
                    }
                }
            }
            Action {
                glyph: "󰍉"
                tooltip: "Filter"
                onClicked: filterField.visible ? browser.closeFilter() : browser.openFilter()
            }
            Action {
                visible: browser.editableFavorites && browser.provider.canFavorite
                glyph: browser.navigation.isFavorite ? "󰓎" : "󰓒"
                tooltip: browser.navigation.isFavorite ? "Remove favorite" : "Add favorite"
                onClicked: browser.navigation.toggleFavorite()
            }
            Action {
                visible: browser.provider.canCreateFolder
                glyph: "󰉗"
                tooltip: "New folder"
                onClicked: browser.askName("folder")
            }
            Action {
                glyph: browser.navigation.showHidden ? "󰈈" : "󰈉"
                tooltip: "Hidden files"
                onClicked: browser.navigation.toggleHidden()
            }
            Action {
                visible: browser.provider.canDownload
                glyph: "󰇚"
                tooltip: "Download"
                enabled: browser.selection.length > 0
                onClicked: browser.downloadSelection()
            }
            Loader {
                active: browser.trailing !== null
                visible: active
                sourceComponent: browser.trailing
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Shared.Config.controlSpacing

            ColumnLayout {
                Layout.fillWidth: false
                Layout.preferredWidth: 130
                Layout.maximumWidth: 130
                Layout.fillHeight: true
                spacing: 0

                ListView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: browser.navigation.places
                    delegate: Item {
                        id: place
                        required property var modelData
                        required property int index
                        // The line between the system folders and the favorites.
                        readonly property bool firstFavorite: modelData.user === true
                            && browser.navigation.places[index - 1]?.user !== true
                        width: ListView.view.width
                        height: Shared.Config.controlHeight + (firstFavorite ? Shared.Config.controlSpacing + 1 : 0)

                        Shared.Separator {
                            visible: place.firstFavorite
                            anchors.left: parent.left
                            anchors.right: parent.right
                            y: Shared.Config.compactSpacing
                        }
                        Item {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: Shared.Config.controlHeight

                            Shared.RowBackground {
                                anchors.fill: parent
                                selected: place.modelData.location === browser.provider.location
                                highlighted: placeMouse.containsMouse || placeDrop.containsDrag
                            }
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Shared.Config.controlSpacing
                                Shared.FileIcon {
                                    iconSize: browser.entryIconSize
                                    kind: place.modelData.kind || (place.modelData.user ? "favorite" : "folder")
                                    color: Shared.Config.text   // The sidebar is white, folders included.
                                }
                                Label { Layout.fillWidth: true; text: place.modelData.label }
                            }
                            MouseArea {
                                id: placeMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: browser.open(place.modelData.location)
                            }
                            DropArea {
                                id: placeDrop
                                anchors.fill: parent
                                keys: ["text/uri-list"]
                                enabled: browser.provider.acceptsDrop(place.modelData.location)
                                onDropped: drop => browser.receive(drop, place.modelData.location)
                            }
                        }
                    }
                }

                // Nothing to tell before the first entries of a folder are there.
                ColumnLayout {
                    id: status
                    objectName: "status"
                    readonly property var stats: browser.navigation.stats
                    readonly property bool known: browser.provider.location !== ""
                        && !(browser.provider.loading && browser.navigation.sorted.length === 0)
                    readonly property string count: !known ? ""
                        : browser.selection.length ? stats.count + " selected"
                        : stats.count + (stats.count === 1 ? " item" : " items")
                    readonly property string size: !known || stats.size < 0 ? ""
                        : (stats.partial ? "≥ " : "") + Types.formatSize(stats.size)
                    Layout.fillWidth: true
                    Layout.leftMargin: Shared.Config.controlSpacing
                    spacing: 0

                    Label { Layout.fillWidth: true; text: status.count; color: Shared.Config.textMuted }
                    Label { Layout.fillWidth: true; text: status.size; color: Shared.Config.textMuted }
                }
            }

            Shared.Separator {
                Layout.preferredWidth: Shared.Config.borderWidth
                Layout.fillHeight: true
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 30
                    Layout.rightMargin: Shared.Config.controlSpacing
                    SortHeader { Layout.fillWidth: true; key: "name"; title: "Name" }
                    SortHeader { Layout.preferredWidth: 80; key: "size"; title: "Size" }
                    SortHeader { Layout.preferredWidth: 120; key: "modified"; title: "Modified" }
                }

                // The new file is named where it will appear.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: Shared.Config.controlSpacing
                    Layout.rightMargin: Shared.Config.controlSpacing
                    visible: browser.prompt === "file"
                    Shared.FileIcon {
                        iconSize: browser.entryIconSize
                        name: fileField.text
                        kind: "file"
                    }
                    Shared.ThemeField {
                        id: fileField
                        Layout.fillWidth: true
                        implicitHeight: 26
                        placeholderText: "name.ext"
                        onAccepted: browser.answerName()
                        Keys.onEscapePressed: browser.cancelPrompt()
                    }
                }

                // Areas behind the list: a ListView child would only cover its rows.
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    Rectangle {
                        anchors.fill: parent
                        z: 1
                        visible: browser.provider.space !== ""
                        color: "transparent"
                        border.width: 1
                        border.color: browser.provider.space === "remote" ? Shared.Config.remoteSpace : Shared.Config.archive
                    }

                    DropArea {
                        anchors.fill: parent
                        keys: ["text/uri-list"]
                        enabled: browser.provider.canPaste
                        onDropped: drop => browser.receive(drop, "")
                    }
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: mouse => {
                            browser.focusList();
                            if (mouse.button === Qt.RightButton)
                                browser.openMenu(this, mouse.x, mouse.y, -1);
                            else
                                browser.navigation.clearSelection();
                        }
                    }
                    ListView {
                        id: list
                        readonly property int rowHeight: 26
                        anchors.fill: parent
                        anchors.margins: browser.provider.space !== "" ? 1 : 0
                        clip: true
                        focus: true
                        activeFocusOnTab: true
                        boundsBehavior: Flickable.StopAtBounds
                        // Dragging moves files; the list scrolls with the wheel and the keyboard.
                        acceptedButtons: Qt.NoButton
                        keyNavigationEnabled: false
                        reuseItems: true
                        model: browser.navigation.visible.length
                        currentIndex: browser.navigation.current
                        highlightFollowsCurrentItem: false
                        function showCurrent() {
                            if (currentIndex >= 0)
                                positionViewAtIndex(currentIndex, ListView.Contain);
                        }
                        onCurrentIndexChanged: showCurrent()
                        // A file appearing in the folder rebuilds the rows: keep the cursor in view.
                        onCountChanged: Qt.callLater(showCurrent)
                        Keys.onPressed: event => event.accepted = browser.handleKey(event.key, event.modifiers, event.text)

                        delegate: Item {
                            id: row
                            required property int index
                            readonly property var entry: browser.navigation.visible[index] ?? null
                            readonly property bool chosen: entry !== null && browser.navigation.selected[entry.id] === true
                            width: list.width
                            height: list.rowHeight

                            Shared.RowBackground {
                                anchors.fill: parent
                                stripe: row.index
                                selected: row.chosen
                                highlighted: pointer.containsMouse || folderDrop.containsDrag
                                border.width: list.activeFocus && list.currentIndex === row.index ? 1 : 0
                                border.color: Shared.Config.accent
                            }
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Shared.Config.controlSpacing
                                anchors.rightMargin: Shared.Config.controlSpacing
                                Shared.FileIcon {
                                    iconSize: browser.entryIconSize
                                    name: row.entry?.name ?? ""
                                    mimeType: row.entry?.mime ?? ""
                                    kind: row.entry?.dir ? "folder" : "file"
                                    link: row.entry?.link ?? ""
                                }
                                Label { Layout.fillWidth: true; text: row.entry?.name ?? "" }
                                Label {
                                    Layout.preferredWidth: 80
                                    text: row.entry ? browser.formatSize(row.entry) : ""
                                    color: row.chosen ? Shared.Config.text : Shared.Config.textMuted
                                }
                                Label {
                                    Layout.preferredWidth: 120
                                    text: row.entry?.modified ? Qt.formatDateTime(row.entry.modified, "dd/MM/yyyy HH:mm") : ""
                                    color: row.chosen ? Shared.Config.text : Shared.Config.textMuted
                                }
                            }

                            DropArea {
                                id: folderDrop
                                anchors.fill: parent
                                keys: ["text/uri-list"]
                                enabled: browser.provider.canPaste && row.entry?.dir === true
                                onDropped: drop => browser.receive(drop, row.entry.id)
                            }
                            MouseArea {
                                id: pointer
                                property point origin
                                property bool keep: false
                                anchors.fill: parent
                                hoverEnabled: true
                                preventStealing: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onPressed: mouse => {
                                    browser.focusList();
                                    if (mouse.button === Qt.RightButton) {
                                        keep = false;
                                        browser.openMenu(pointer, mouse.x, mouse.y, row.index);
                                        return;
                                    }
                                    origin = Qt.point(mouse.x, mouse.y);
                                    // Pressing a selected row may start dragging the whole selection.
                                    keep = row.chosen && mouse.modifiers === Qt.NoModifier;
                                    if (!keep)
                                        browser.navigation.select(row.index,
                                            (mouse.modifiers & Qt.ShiftModifier) !== 0,
                                            (mouse.modifiers & Qt.ControlModifier) !== 0);
                                    else
                                        browser.navigation.current = row.index;
                                }
                                onReleased: {
                                    if (keep && !carrier.Drag.active)
                                        browser.navigation.select(row.index, false, false);
                                }
                                onDoubleClicked: mouse => {
                                    if (mouse.button === Qt.LeftButton && mouse.modifiers === Qt.NoModifier)
                                        browser.navigation.activate(row.index);
                                }
                                onPositionChanged: mouse => {
                                    if ((pressedButtons & Qt.LeftButton) && browser.provider.canDrag && !carrier.Drag.active
                                            && Math.hypot(mouse.x - origin.x, mouse.y - origin.y) > 10) {
                                        keep = false;
                                        browser.startDrag();
                                    }
                                }
                            }
                        }
                    }
                    Label {
                        anchors.centerIn: parent
                        visible: list.count === 0
                        text: browser.provider.loading ? "Loading…"
                            : browser.navigation.filter !== "" ? "No match" : "Empty folder"
                        color: Shared.Config.textMuted
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: browser.provider.cancellable
            Label { Layout.fillWidth: true; text: "󰔟  Opening…" }
            Action { text: "Cancel"; onClicked: browser.navigation.cancel() }
        }
        // One line for whatever needs an answer or an explanation.
        RowLayout {
            Layout.fillWidth: true
            visible: (browser.jobs?.conflicts.length ?? 0) > 0
            Label {
                Layout.fillWidth: true
                text: visible ? "Already exists: " + browser.jobs.conflicts.slice(0, 3).join(", ")
                    + (browser.jobs.conflicts.length > 3 ? " (+" + (browser.jobs.conflicts.length - 3) + ")" : "") : ""
                color: Shared.Config.stateWarning
            }
            Action { text: "Keep both"; onClicked: browser.jobs.resolve("keep") }
            Action { text: "Skip"; onClicked: browser.jobs.resolve("skip") }
            Action { text: "Cancel"; onClicked: browser.jobs.cancel() }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: browser.jobs?.busy ?? false
            Label { Layout.fillWidth: true; text: "󰔟  " + (browser.jobs?.message ?? "") }
            Action { text: "Cancel"; onClicked: browser.jobs.cancel() }
        }
        Label {
            Layout.fillWidth: true
            visible: browser.information !== "" && browser.problem === ""
            text: browser.information
            wrapMode: Text.Wrap
            color: Shared.Config.textSecondary
        }
        RowLayout {
            Layout.fillWidth: true
            visible: browser.problem !== ""
            Label {
                Layout.fillWidth: true
                text: browser.problem
                wrapMode: Text.Wrap
                color: Shared.Config.danger
            }
            Action {
                glyph: "󰅖"
                tooltip: "Dismiss"
                onClicked: {
                    browser.navigation.error = "";
                    browser.jobs?.dismiss();
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: browser.prompt === "folder" || browser.prompt === "rename"
            Label { text: browser.prompt === "folder" ? "New folder" : "Rename" }
            Shared.ThemeField {
                id: nameField
                Layout.fillWidth: true
                implicitHeight: Shared.Config.controlHeight
                onAccepted: browser.answerName()
                Keys.onEscapePressed: browser.cancelPrompt()
            }
            Action { text: "Apply"; onClicked: browser.answerName() }
            Action { text: "Cancel"; onClicked: browser.cancelPrompt() }
        }
    }

    Shared.ActionMenu {
        id: menu
        onClosed: if (browser.prompt === "") browser.focusList()
    }

    function startDrag() {
        carrier.ids = navigation.selectedIds();
        carrier.internal = false;
        carrier.Drag.mimeData = { "text/uri-list": navigation.selectedIds()
            .map(id => provider.urlFor(id)).join("\r\n") };
        carrier.Drag.active = true;
    }
    // Inside the browser a drag moves, or copies with Ctrl. From another application it
    // always copies, so that nothing leaves its place unexpectedly.
    function receive(drop, target) {
        if (!drop.hasUrls)
            return;
        if (drop.source === carrier)
            carrier.internal = true;
        const move = drop.source === carrier && drop.proposedAction === Qt.MoveAction;
        drop.accept(move ? Qt.MoveAction : Qt.CopyAction);
        provider.drop(drop.urls.map(String), target, move);
    }

    Item {
        id: carrier
        property var ids: []
        property bool internal: false
        Drag.dragType: Drag.Automatic
        Drag.supportedActions: Qt.CopyAction | Qt.MoveAction
        Drag.proposedAction: Qt.MoveAction
        Drag.onDragFinished: action => {
            carrier.Drag.active = false;
            if (!carrier.internal && action !== Qt.IgnoreAction)
                browser.provider.dragged(carrier.ids);
            browser.provider.refresh();
        }
    }
}
