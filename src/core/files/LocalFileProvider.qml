pragma ComponentBehavior: Bound

import QtCore
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io
import "../paths"
import "../ui/FileTypes.js" as Types

// Local files: FolderListModel lists and watches, files.py checks the directory, reports the
// symbolic links FolderListModel cannot tell apart, and performs the operations.
FileProvider {
    id: provider

    required jobs
    property bool browseArchives: true  // Whether an archive is entered like a folder.
    property var links: ({})
    property bool writable: false
    property var model: null
    property string wanted: ""
    property string probing: ""
    property bool outdated: false       // The model changed while the next rebuild waits.

    home: Paths.home
    canOpen: tools.open === true
    canCopy: tools.clipboard === true
    canPaste: tools.clipboard === true && writable
    canCreateFolder: writable
    canCreateFile: writable
    canRename: writable
    canTrash: tools.trash === true && writable
    canDrag: true
    canFavorite: true

    // Documents live in Desktop/Documents, which is synced, not in the XDG documents folder.
    places: [["Home", StandardPaths.HomeLocation], ["Desktop", StandardPaths.DesktopLocation],
        ["Documents", StandardPaths.DesktopLocation, "/Documents"], ["Downloads", StandardPaths.DownloadLocation],
        ["Pictures", StandardPaths.PicturesLocation]]
        .map(place => ({ label: place[0],
            location: localPath(StandardPaths.writableLocation(place[1])) + (place[2] ?? ""),
            kind: ({ Home: "home", Desktop: "desktop", Downloads: "downloads" })[place[0]] || "folder" }))
        .filter((place, index, all) => place.location !== ""
            && all.findIndex(other => other.location === place.location) === index)
        .concat([{ label: "Root", location: "/", kind: "disk" }])

    function localPath(url) {
        return decodeURIComponent(String(url).replace(/^file:\/\//, ""));
    }
    function acceptsDrop(target) { return true; }
    function isArchive(name) {
        return browseArchives && tools.archives === true && Types.mountable.test(name);
    }
    function urlFor(id) {
        return "file://" + id.split("/").map(encodeURIComponent).join("/");
    }
    function join(directory, name) {
        return (directory === "/" ? "" : directory) + "/" + name;
    }
    function resolve(text) {
        let path = text.startsWith("file://") ? localPath(text) : text;
        if (path === "~" || path.startsWith("~/"))
            path = home + path.slice(1);
        else if (!path.startsWith("/"))
            path = join(location, path);
        const parts = [];
        for (const part of path.split("/")) {
            if (part === "..")
                parts.pop();
            else if (part !== "" && part !== ".")
                parts.push(part);
        }
        return "/" + parts.join("/");
    }

    function go(target) {
        wanted = target;
        loading = true;
        if (!probe.running)
            startProbe();
    }
    function refresh() {
        if (location !== "")
            go(wanted || location);
    }

    function startProbe() {
        probing = wanted;
        probe.command = ["python3", "-IB", jobs.script, "probe", probing];
        probe.running = true;
    }

    function probed(result) {
        if (wanted !== probing) {
            startProbe();
            return;
        }
        wanted = "";
        if (!result || result.error) {
            loading = false;
            failed(probing, result ? result.error : "The folder could not be read");
            return;
        }
        const moved = location !== result.path;
        // The model reports its own changes: only what the probe adds can call for a rebuild.
        const stale = !same(links, result.links) || tools.archives !== result.tools.archives;
        links = result.links;
        writable = result.writable;
        tools = result.tools;
        if (moved || !model) {
            if (model)
                model.destroy();
            model = null;
            entries = [];
            location = result.path;
            cooldown.stop();
            outdated = false;
            model = listing.createObject(provider, { folder: urlFor(result.path) });
        } else if (stale) {
            rebuild();
        } else if (model.status === FolderListModel.Ready) {
            loading = false;
        }
        arrived(location);
    }

    function same(left, right) {
        const names = Object.keys(left);
        return names.length === Object.keys(right).length && names.every(name => left[name] === right[name]);
    }
    function unchanged(list) {
        return list.length === entries.length && list.every((entry, row) => {
            const old = entries[row];
            return entry.name === old.name && entry.size === old.size && entry.dir === old.dir
                && entry.link === old.link && entry.container === old.container && entry.id === old.id
                && Number(entry.modified) === Number(old.modified);
        });
    }

    // A rebuild reorders the whole folder: while files keep arriving, rebuilds are spaced by
    // twice what the last one took. The signals of one change make one call.
    function changed() { Qt.callLater(cooldown.running ? settle : rebuild); }
    // A removal never waits, so that a name removed then created again is seen as gone. The
    // model resets all its rows on any change: only reading the names tells a removal.
    function settle() {
        if (!cooldown.running) {
            rebuild();
            return;
        }
        if (!model || model.status !== FolderListModel.Ready)
            return;
        // A plain object: Set and Map search linearly in this engine.
        const present = Object.create(null);
        const count = model.count;
        for (let row = 0; row < count; row++)
            present[model.get(row, "fileName")] = true;
        if (entries.some(entry => entry.link !== "broken" && present[entry.name] !== true))
            rebuild();
        else
            outdated = true;
    }

    function rebuild() {
        if (!model || model.status !== FolderListModel.Ready)
            return;
        const started = Date.now();
        outdated = false;
        const list = [], listed = {};
        const count = model.count;
        for (let row = 0; row < count; row++) {
            const name = model.get(row, "fileName");
            listed[name] = true;
            const dir = model.get(row, "fileIsDir");
            list.push({ id: join(location, name), name: name, dir: dir,
                size: model.get(row, "fileSize"), modified: model.get(row, "fileModified"),
                link: links[name] || "", container: !dir && isArchive(name) });
        }
        // Broken links are absent from FolderListModel but must stay visible and removable.
        for (const name in links) {
            if (links[name] === "broken" && !listed[name])
                list.push({ id: join(location, name), name: name, dir: false, size: 0,
                    modified: null, link: "broken" });
        }
        // A folder that empties may have been removed: the probe tells, and navigation climbs.
        const emptied = list.length === 0 && entries.length > 0;
        const differs = !unchanged(list);
        if (differs)
            entries = list;     // Orders and draws before returning: counted below.
        loading = false;
        if (differs) {
            cooldown.interval = Math.max(100, Math.min(1000, 2 * (Date.now() - started)));
            cooldown.restart();
        }
        if (emptied)
            Qt.callLater(refresh);
    }

    property Timer cooldown: Timer {
        onTriggered: {
            if (provider.outdated)
                provider.rebuild();
        }
    }

    function open(ids) { jobs.start({ op: "open", sources: ids }, "", false); }
    function copy(ids, cut) { jobs.start({ op: "clip", sources: ids, cut: cut }, "", false); }
    function paste() { jobs.start({ op: "paste", target: location }, "Pasting…", true); }
    function drop(urls, id, move) {
        jobs.start({ op: "drop", urls: urls.map(String), target: id || location, move: move },
            move ? "Moving…" : "Copying…", true);
    }
    function createFolder(name) {
        jobs.start({ op: "mkdir", target: location, name: name }, "", false);
    }
    function createFile(name) {
        jobs.start({ op: "mkfile", target: location, name: name }, "", false);
    }
    function diskPath(target) { return target; }
    function pathText(target) { return target; }
    function rename(id, name) {
        jobs.start({ op: "rename", sources: [id], name: name }, "", false);
    }
    function trash(ids) { jobs.start({ op: "trash", sources: ids }, "Moving to the trash…", true); }

    property Process probe: Process {
        property var result: null
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    provider.probe.result = JSON.parse(text);
                } catch (_) {
                    provider.probe.result = null;
                }
            }
        }
        onStarted: result = null
        onRunningChanged: {
            if (!running)
                Qt.callLater(() => provider.probed(provider.probe.result));
        }
    }

    property Component listing: Component {
        FolderListModel {
            id: folderModel
            showHidden: true
            showDotAndDotDot: false
            showDirsFirst: false
            sortField: FolderListModel.Unsorted
            // The signals of one change make one rebuild.
            onStatusChanged: provider.changed()
            onRowsInserted: provider.changed()
            onRowsRemoved: provider.changed()
            onDataChanged: provider.changed()
            onModelReset: provider.changed()
            onLayoutChanged: provider.changed()
        }
    }

    property Connections operations: Connections {
        target: provider.jobs
        function onChanged() { provider.refresh(); }
    }
}
