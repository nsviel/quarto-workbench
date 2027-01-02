pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../files"
import "../ui" as Shared
import "layout"

// content/ folder of the current document: a compact browser and a viewer of what it points at.
// Drag a file from either onto the editor to insert it. File operations are those of Files.
ColumnLayout {
    id: root

    required property var backend
    required property var app
    property var expanded: ({})
    property var selected: []
    property string current: ""
    property real split: 0         // Manual share of the available height. Zero fits the content.
    signal splitMoved(real share)
    readonly property var rows: flatten(backend.resources.items, 0, expanded)
    readonly property int rowHeight: 22
    readonly property int rowInset: 2
    readonly property int indent: 12
    readonly property real widestFile: measureFiles(rows)
    readonly property int columns: chooseColumns(rows, list.width, body.browserLimit, widestFile)
    readonly property var bands: packRows(rows, columns)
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

    FontMetrics {
        id: nameMetrics
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }

    component ResourceIcon: FileIcon { iconSize: 15 }
    ResourceIcon {
        id: iconMetrics
        visible: false
    }

    function measureFiles(items) {
        let widest = 0;
        for (const item of items) {
            if (item.kind === "directory")
                continue;
            const margins = rowInset + item.depth * indent + 2 * Shared.Config.compactSpacing;
            widest = Math.max(widest, Math.ceil(nameMetrics.advanceWidth(item.name))
                + iconMetrics.implicitWidth + margins);
        }
        return widest;
    }

    function chooseColumns(items, width, height, widest) {
        const limit = widest ? Math.max(1, Math.min(items.length, Math.floor(width / widest))) : 1;
        // Use the fewest columns that keep the names intact and fit without scrolling.
        let columns = 1;
        let bands = packRows(items, columns);
        while (columns < limit && bands.length * rowHeight > height) {
            columns++;
            bands = packRows(items, columns);
        }
        return columns;
    }

    // A folder starts a full-width band. Only consecutive files at the same depth share a band.
    function packRows(items, columnCount) {
        const packed = [];
        let files = [];
        for (const item of items) {
            const folder = item.kind === "directory";
            if (files.length && (folder || files.length === columnCount || item.depth !== files[0].depth)) {
                packed.push(files);
                files = [];
            }
            if (folder)
                packed.push([item]);
            else
                files.push(item);
        }
        if (files.length)
            packed.push(files);
        return packed;
    }

    function revealEntry(path) {
        const index = bands.findIndex(band => band.some(item => item.path === path));
        if (index >= 0)
            list.positionViewAtIndex(index, ListView.Contain);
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
        const band = bands[list.indexAt(at.x, at.y + list.contentY)];
        const item = band?.[band[0].kind === "directory" ? 0
            : Math.floor(at.x / list.cellWidth)];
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
        Qt.callLater(() => Qt.callLater(() => root.revealEntry(root.current)));
    }

    function refresh() {
        if (app.doc)
            backend.send("resources", {doc: app.doc});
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
            revealEntry(current);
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
            files && chosen.length === 1 && action("Open", "󰝰", () => openExternally(chosen[0].path)),
            chosen.length === 1 && chosen[0].kind === "directory"
                && action("Open in File Manager", "󰝰", () => openExternally(chosen[0].path))
        ], offered, [
            provider.canCopy && action("Copy", "󰆏", () => provider.copy(entries.map(one => one.id), false)),
            provider.canRename && entries.length === 1 && action("Rename", "󰏫",
                () => app.askName("Rename (references are not rewritten)", entries[0].name,
                    name => provider.rename(entries[0].id, name)))
        ], [
            provider.canTrash && action("Trash", "󰩺",
                () => provider.trash(entries.map(one => one.id)), {danger: true})
        ]] : [[backend.resources.root && action("Open in File Manager", "󰝰",
            () => openExternally(backend.resources.root))], offered];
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
            if (hovered && !list.activeFocus && !root.Window.activeFocusItem?.keepsKeyboard) {
                root.focusBefore = root.Window.activeFocusItem;
                list.forceActiveFocus();
            } else if (!hovered && list.activeFocus) {
                list.focus = false;
                root.focusBefore?.forceActiveFocus();
            }
        }
    }

    Shared.PanelHeader {
        id: header
        Layout.fillWidth: true
        implicitHeight: Shared.Config.tabHeight
        objectName: "resourcesHeader"
        glyph: ""
        title: "Resources"
        detail: root.app.shortNames[root.app.doc] ?? ""

        TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: point => root.openMenu(header, point.position.x, point.position.y, null)
        }
    }

    Item {
        id: body
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true

        readonly property real availableHeight: Math.max(0, height - divider.height)
        readonly property real minimumHeight: Math.min(availableHeight / 2, 2 * root.rowHeight)
        readonly property int browserLimit: browserHeight(availableHeight * (root.split || 0.45))
        function browserHeight(wanted) {
            return Math.round(Math.max(minimumHeight, Math.min(availableHeight - minimumHeight, wanted)));
        }

        MouseArea {
            anchors.fill: list
            acceptedButtons: Qt.RightButton
            onClicked: mouse => root.openMenu(this, mouse.x, mouse.y, null)
        }

        ListView {
            id: list
            objectName: "resourceTree"
            width: parent.width
            height: root.split > 0 ? body.browserLimit : Math.min(body.browserLimit, root.bands.length * root.rowHeight)
            readonly property real cellWidth: width / root.columns
            clip: true
            model: root.bands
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

            delegate: Row {
                id: band
                required property var modelData
                width: ListView.view.width
                height: root.rowHeight

                Repeater {
                    model: band.modelData
                    delegate: Item {
                        id: cell
                        required property var modelData
                        readonly property bool folder: modelData.kind === "directory"
                        width: folder ? band.width : list.cellWidth
                        height: band.height

                        Shared.RowBackground {
                            anchors.fill: parent
                            treeRow: true
                            selected: root.selected.includes(cell.modelData.path)
                            highlighted: handle.containsMouse || root.dropFolder === cell.modelData.path
                            border.width: root.dropFolder === cell.modelData.path
                                || list.activeFocus && root.current === cell.modelData.path ? Shared.Config.borderWidth : 0
                            border.color: Shared.Config.focusRing
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: root.rowInset + cell.modelData.depth * root.indent
                            anchors.rightMargin: Shared.Config.compactSpacing
                            spacing: Shared.Config.compactSpacing
                            ResourceIcon {
                                name: cell.modelData.name
                                kind: cell.folder ? (cell.modelData.open ? "folderOpen" : "folder") : "file"
                            }
                            Shared.Caption {
                                Layout.fillWidth: true
                                text: cell.modelData.name
                                font: nameMetrics.font
                                elide: Text.ElideMiddle
                            }
                        }
                        Handle {
                            id: handle
                            anchors.fill: parent
                            pane: root
                            item: cell.modelData
                            onPicked: modifiers => {
                                list.forceActiveFocus();
                                root.choose(cell.modelData.path, modifiers);
                                if (cell.folder && !(modifiers & Qt.ControlModifier))
                                    root.fold(cell.modelData, !cell.modelData.open);
                            }
                        }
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
            horizontal: true
            y: list.height
            width: parent.width
            height: implicitHeight
            onMoved: delta => {
                if (body.availableHeight > 0)
                    root.splitMoved(body.browserHeight(list.height + delta) / body.availableHeight);
            }
        }

        FileViewer {
            id: viewer
            objectName: "resourceViewer"
            y: divider.y + divider.height
            width: parent.width
            height: parent.height - y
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
            Shared.PopupActionButton {
                anchors.top: parent.top
                anchors.right: parent.right
                compact: true
                quiet: true
                glyph: "×"
                visible: viewer.pictured && viewer.type !== "pdf"
                Accessible.name: "Deselect image"
                onClicked: {
                    root.selected = root.selected.filter(path => path !== root.current);
                    root.current = "";
                }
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
