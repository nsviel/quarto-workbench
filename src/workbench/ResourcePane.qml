pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../files"
import "../ui" as Shared
import "layout"

// content/ folder of the current document: a compact tree and a viewer of what it points at.
// Drag a file from either onto the editor to insert it. File operations are those of Files.
ColumnLayout {
    id: root

    required property var backend
    required property var app
    property var expanded: ({})
    property var selected: []
    property string current: ""
    property real split: 0.45      // Share of the width taken by the tree.
    property bool open: true
    property bool maximized: false
    signal toggled()
    signal maximizeRequested()
    signal splitMoved(real share)
    readonly property var rows: flatten(backend.resources.items, 0, expanded)
    readonly property var entry: find(backend.resources.items, current)
    spacing: Shared.Config.compactSpacing

    function flatten(items, depth, open) {
        let result = [];
        for (const item of items) {
            const shown = item.kind === "directory" && open[item.path] !== false;
            result.push(Object.assign({depth, open: shown}, item));
            if (shown)
                result = result.concat(flatten(item.children, depth + 1, open));
        }
        return result;
    }

    function find(items, path) {
        for (const item of items) {
            if (item.path === path)
                return item;
            const inside = item.kind === "directory" && path.startsWith(item.path + "/");
            if (inside)
                return find(item.children, path);
        }
        return null;
    }

    // Files dragged from another application: the folder they would go into, "" for the usual one.
    property string dropFolder: ""

    // The folder of the row under a point of the panel's body: its own, or the one holding a file.
    function folderAt(x, y) {
        const at = body.mapToItem(list, x, y);
        if (at.x < 0 || at.x >= list.width || at.y < 0 || at.y >= list.height)
            return "";
        const item = rows[list.indexAt(at.x, at.y + list.contentY)];
        if (!item)
            return "";
        return item.kind === "directory" ? item.path : item.path.slice(0, item.path.lastIndexOf("/"));
    }

    function take(urls, directory) {
        const files = urls.map(url => decodeURIComponent(String(url).replace(/^file:\/\//, "")));
        backend.send("import", {doc: app.doc, files, directory});
    }

    // What was just imported is unfolded, selected and in view.
    function reveal(paths) {
        const changed = Object.assign({}, expanded);
        for (const path of paths) {
            for (let at = path.lastIndexOf("/"); at > 0; at = path.lastIndexOf("/", at - 1))
                changed[path.slice(0, at)] = true;
        }
        expanded = changed;
        selected = paths;
        current = paths[paths.length - 1] ?? "";
        // After the list has put itself back where it was.
        Qt.callLater(() => Qt.callLater(() => {
            const index = rows.findIndex(row => row.path === current);
            if (index >= 0)
                list.positionViewAtIndex(index, ListView.Contain);
        }));
    }

    // The whole opened folder rather than the files beside the document.
    property bool wide: false

    function refresh() {
        if (app.doc)
            backend.send("resources", {doc: app.doc, wide});
    }

    function choose(path, modifiers) {
        current = path;
        selected = modifiers & Qt.ControlModifier
            ? (selected.includes(path) ? selected.filter(item => item !== path) : selected.concat([path]))
            : [path];
    }

    function fold(item, open) {
        expanded = Object.assign({}, expanded, {[item.path]: open});
    }

    function openExternally(path) {
        backend.send("external", {path});
    }

    function trashSelected() {
        if (provider.canTrash && selected.length)
            provider.trash(selected.slice());
    }

    // Arrows move through the rows, and fold or unfold folders; Del sends the selection to the
    // trash.
    function handleKey(key) {
        const at = rows.findIndex(row => row.path === current);
        const item = rows[at];
        let next = -1;
        if (key === Qt.Key_Down) next = Math.min(rows.length - 1, at + 1);
        else if (key === Qt.Key_Up) next = Math.max(0, at - 1);
        else if (key === Qt.Key_Home) next = 0;
        else if (key === Qt.Key_End) next = rows.length - 1;
        else if (key === Qt.Key_Right && item?.kind === "directory") fold(item, true);
        else if (key === Qt.Key_Left && item?.open) fold(item, false);
        else if (key === Qt.Key_Left && item) next = rows.findIndex(row =>
            row.path === item.path.slice(0, item.path.lastIndexOf("/")));
        else if ((key === Qt.Key_Return || key === Qt.Key_Enter) && item) {
            if (item.kind === "directory")
                fold(item, !item.open);
            else
                openExternally(item.path);
        } else if (key === Qt.Key_Delete) trashSelected();
        else return false;
        if (next >= 0 && rows[next]) {
            choose(rows[next].path, Qt.NoModifier);
            list.positionViewAtIndex(next, ListView.Contain);
        }
        return true;
    }

    // Right click on an entry, or beside them with null: the actions of the Files panel.
    function openMenu(anchor, x, y, item) {
        if (item && !selected.includes(item.path))
            choose(item.path, Qt.NoModifier);
        const chosen = item ? selected.map(path => find(backend.resources.items, path)).filter(Boolean) : [];
        const entries = chosen.map(one => ({id: one.path, name: one.name, dir: one.kind === "directory",
            link: ""}));
        const action = (text, glyph, run, more) => Object.assign({text, glyph, run}, more);
        const files = chosen.length > 0 && chosen.every(one => one.kind !== "directory");
        const offered = contextActions.offered(provider, entries)
            .map(one => action(one.text, one.glyph, one.run));
        const groups = item ? [[
            files && chosen.length === 1 && action("Insert in the editor", "󰁍",
                () => app.insertResource(chosen[0].path)),
            files && chosen.length === 1 && action("Open", "󰝰", () => openExternally(chosen[0].path))
        ], offered, [
            provider.canCopy && action("Copy", "󰆏", () => provider.copy(entries.map(one => one.id), false)),
            provider.canRename && entries.length === 1 && action("Rename", "󰏫",
                () => app.askName("Rename (references are not rewritten)", entries[0].name,
                    name => provider.rename(entries[0].id, name)))
        ], [
            provider.canTrash && action("Trash", "󰩺",
                () => provider.trash(entries.map(one => one.id)), {danger: true})
        ]] : [offered, [action("Refresh", "󰑐", () => root.refresh())]];
        const result = [];
        for (const group of groups.map(items => items.filter(Boolean)).filter(items => items.length))
            result.push(...(result.length ? [{separator: true}] : []), ...group);
        menu.entries = result;
        menu.openAt(anchor, x, y);
    }

    ContextActions { id: contextActions }
    FileJobs {
        id: jobs
        adopting: false
        onChanged: root.refresh()
        onErrorChanged: if (error) {
            root.app.notify(error, true);
            dismiss();
        }
    }
    // Looks at the shown folder to know what this computer can do with its files.
    LocalFileProvider {
        id: provider
        jobs: jobs
    }
    Connections {
        target: root.backend
        function onResourcesChanged() {
            const items = root.backend.resources.items;
            root.selected = root.selected.filter(path => root.find(items, path));
            if (!root.find(items, root.current))
                root.current = "";
            const folder = root.backend.resources.root;
            if (folder && provider.location !== folder)
                provider.go(folder);
        }
    }

    // Press, then either a click or a drag to the editor.
    component Handle: MouseArea {
        required property var pane
        property var item: null
        property point origin: Qt.point(0, 0)
        property bool dragging: false
        readonly property bool draggable: item !== null && item.kind !== "directory"
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        hoverEnabled: true
        preventStealing: true
        signal picked(int modifiers)

        onPressed: mouse => {
            origin = Qt.point(mouse.x, mouse.y);
            dragging = false;
            if (mouse.button === Qt.RightButton)
                pane.openMenu(this, mouse.x, mouse.y, item);
        }
        onPositionChanged: mouse => {
            if (!(pressedButtons & Qt.LeftButton) || !draggable)
                return;
            if (!dragging && Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) < 10)
                return;
            dragging = true;
            pane.app.dragResource(item.name, this, mouse.x, mouse.y);
        }
        onReleased: mouse => {
            if (dragging)
                pane.app.dropResource(item.path, this, mouse.x, mouse.y);
            else if (mouse.button === Qt.LeftButton)
                picked(mouse.modifiers);
            dragging = false;
        }
        onDoubleClicked: mouse => {
            if (mouse.button === Qt.LeftButton && draggable)
                pane.openExternally(item.path);
        }
    }

    // While the pointer is over the panel its keys work; the keyboard then goes back to where it was.
    property Item focusBefore: null
    HoverHandler {
        onHoveredChanged: {
            if (hovered && root.open && !list.activeFocus && !root.Window.activeFocusItem?.keepsKeyboard) {
                root.focusBefore = root.Window.activeFocusItem;
                list.forceActiveFocus();
            } else if (!hovered && list.activeFocus) {
                list.focus = false;
                root.focusBefore?.forceActiveFocus();
            }
        }
    }

    PaneHeader {
        Layout.fillWidth: true
        above: Shared.Config.compactSpacing
        objectName: "resourcesHeader"
        title: "Resources"
        detail: root.app.shortNames[root.app.doc] ?? ""
        summary: root.backend.resources.root.split("/").pop() || ""
        open: root.open
        onToggled: root.toggled()
        actions: [
            Shared.PopupActionButton {
                compact: true
                quiet: true
                glyph: root.wide ? "󰈔" : "󰙅"
                tooltip: root.wide ? "Show the files of the document" : "Show the whole project"
                onClicked: {
                    root.wide = !root.wide;
                    root.refresh();
                }
            },
            Shared.PopupActionButton {
                compact: true; quiet: true; glyph: "󰑐"; tooltip: "Refresh"
                onClicked: root.refresh()
            },
            Shared.PopupActionButton {
                compact: true
                quiet: true
                glyph: "󰝰"
                tooltip: "Open the folder"
                enabled: !!root.backend.resources.root
                onClicked: root.openExternally(root.backend.resources.root)
            },
            Shared.ExpandButton {
                objectName: "maximizeResources"
                compact: true
                expanded: root.maximized
                onClicked: root.maximizeRequested()
            }
        ]
    }

    Item {
        id: body
        visible: root.open
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        readonly property real treeWidth: Math.round(Math.max(90, Math.min(width - 90 - divider.width,
            width * root.split)))

        MouseArea {
            width: body.treeWidth
            height: parent.height
            acceptedButtons: Qt.RightButton
            onClicked: mouse => root.openMenu(this, mouse.x, mouse.y, null)
        }

        ListView {
            id: list
            objectName: "resourceTree"
            width: body.treeWidth
            height: parent.height
            clip: true
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            interactive: false
            keyNavigationEnabled: false
            Keys.onPressed: event => event.accepted = root.handleKey(event.key)
            // The list is rebuilt when a folder folds: keep where it was.
            property real kept: 0
            onContentYChanged: if (count) kept = contentY - originY
            onModelChanged: Qt.callLater(() => contentY = originY
                + Math.max(0, Math.min(kept, contentHeight - height)))

            delegate: Item {
                id: row
                required property var modelData
                required property int index
                readonly property bool folder: modelData.kind === "directory"
                width: ListView.view.width
                height: 22

                Shared.RowBackground {
                    anchors.fill: parent
                    treeRow: true
                    selected: root.selected.includes(row.modelData.path)
                    highlighted: handle.containsMouse || root.dropFolder === row.modelData.path
                    border.width: root.dropFolder === row.modelData.path
                        || list.activeFocus && root.current === row.modelData.path ? Shared.Config.borderWidth : 0
                    border.color: Shared.Config.focusRing
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 2 + row.modelData.depth * 12
                    anchors.rightMargin: 4
                    spacing: 4
                    FileIcon {
                        iconSize: 15
                        name: row.modelData.name
                        kind: row.folder ? (row.modelData.open ? "folderOpen" : "folder") : "file"
                    }
                    Shared.Caption {
                        Layout.fillWidth: true
                        text: row.modelData.name
                        elide: Text.ElideMiddle
                    }
                }
                Handle {
                    id: handle
                    anchors.fill: parent
                    pane: root
                    item: row.modelData
                    onPicked: modifiers => {
                        list.forceActiveFocus();
                        root.choose(row.modelData.path, modifiers);
                        if (row.folder && !(modifiers & Qt.ControlModifier))
                            root.fold(row.modelData, !row.modelData.open);
                    }
                }
            }
        }

        // As in the structure: a MouseArea takes the wheel of every pointing device, which a
        // WheelHandler does not.
        MouseArea {
            anchors.fill: list
            acceptedButtons: Qt.NoButton
            onWheel: event => list.contentY = Math.max(list.originY,
                Math.min(list.originY + Math.max(0, list.contentHeight - list.height),
                    list.contentY - (event.pixelDelta.y || event.angleDelta.y * 0.65)))
        }

        Splitter {
            id: divider
            objectName: "resourceDivider"
            x: body.treeWidth
            width: implicitWidth
            height: parent.height
            onMoved: delta => root.splitMoved(Math.max(0.15, Math.min(0.85,
                (body.treeWidth + delta) / body.width)))
        }

        FileViewer {
            id: viewer
            objectName: "resourceViewer"
            x: divider.x + divider.width + Shared.Config.compactSpacing
            width: body.width - x
            height: parent.height
            path: root.entry?.path ?? ""
            name: root.entry?.name ?? ""
            directory: root.entry?.kind === "directory"
            size: root.entry?.size ?? -1
            stamp: root.entry?.modified ?? 0

            Handle {
                anchors.fill: parent
                pane: root
                item: root.entry
            }
        }

        DropArea {
            id: intake
            anchors.fill: parent
            onPositionChanged: drag => root.dropFolder = root.folderAt(drag.x, drag.y)
            onExited: root.dropFolder = ""
            onDropped: drop => {
                const directory = root.folderAt(drop.x, drop.y);
                root.dropFolder = ""
                if (!root.app.doc || !drop.hasUrls)
                    return;
                root.take(drop.urls, directory);
                drop.accept();
            }
        }
        // Says that the files held over the panel will be taken.
        Rectangle {
            anchors.fill: parent
            visible: intake.containsDrag
            color: "transparent"
            border.width: Shared.Config.borderWidth
            border.color: Shared.Config.accent
        }
    }

    Shared.ActionMenu { id: menu }
}
