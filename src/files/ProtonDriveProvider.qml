pragma ComponentBehavior: Bound

import QtCore
import QtQuick

// Proton Drive "My files". Listings, their cache and the session state belong to the Drive
// service of the shell; operations go through files.py with the same CLI.
FileProvider {
    id: provider

    required jobs
    required property var service       // ProtonDriveService

    readonly property string scheme: "proton-drive:"
    readonly property string rootName: "Proton Drive"
    readonly property bool available: service !== null && service.monitoring && service.state !== "unavailable"
    readonly property bool listed: location !== "" && service?.folders[pathOf(location)] !== undefined
    property string wanted: ""
    property string awaited: ""     // The folder whose listing the navigation waits for.
    property var shownNodes: null   // The cached listing `entries` was made from.
    // Parent of every folder the cache knows, indexed once per change of the cache.
    readonly property var parents: index(service?.folders)
    loading: wanted !== ""
    property bool stale: false

    home: scheme + service?.rootPath
    places: available ? [{ label: rootName, location: home, kind: "cloud" }] : []
    canOpen: listed
    canCopy: listed
    canPaste: listed
    canCreateFolder: listed
    canRename: listed
    canTrash: listed
    canDownload: listed
    canDrag: true
    notice: service?.state === "signIn" ? "Sign-in required: open the Proton panel"
        : stale ? "Could not refresh: showing the last known list" : ""

    function pathOf(target) { return target.slice(scheme.length).split("#")[0]; }
    function nameOf(target) {
        const detail = target.split("#")[1] || "";
        return detail ? decodeURIComponent(detail.slice(2)) : rootName;
    }
    function reference(node) {
        return scheme + node.path + "#" + (node.directory ? "d" : "f") + ":" + encodeURIComponent(node.label);
    }
    // Folders from the root to `target`, as far as the cached listings know them.
    function index(folders) {
        const found = {};
        for (const listedPath in folders) {
            for (const node of folders[listedPath]) {
                if (node.directory)
                    found[node.path] = { parent: listedPath, node: node };
            }
        }
        return found;
    }
    function chain(target) {
        const result = [];
        let path = pathOf(target);
        while (parents[path] && result.length < 64) {
            result.unshift(reference(parents[path].node));
            path = parents[path].parent;
        }
        if (!result.length && pathOf(target) !== service.rootPath)
            result.push(target);
        return [home].concat(result);
    }
    function parentOf(target) {
        const folders = chain(target);
        return folders.length > 1 ? folders[folders.length - 2] : home;
    }
    function labelOf(target) { return target.startsWith(scheme + "?") ? rootName : nameOf(target); }
    function displayPath(target) { return target === "" ? "" : chain(target).map(nameOf).join("/"); }
    function trail(target) {
        return target === "" ? [] : chain(target).map(folder => ({ label: nameOf(folder), location: folder }));
    }
    // A typed path is followed name by name once the listings arrive.
    function resolve(text) {
        const names = text.split("/").filter(part => part !== "" && part !== rootName);
        return names.length ? scheme + "?" + names.map(encodeURIComponent).join("/") : home;
    }
    space: "remote"
    function urlFor(id) { return id; }
    function acceptsDrop(target) { return available; }

    cancellable: wanted !== "" && awaited !== ""
    function cancel() {
        wanted = "";
        awaited = "";
    }

    function go(target) {
        awaited = "";
        wanted = target;
        Qt.callLater(advance);
    }
    function refresh() {
        if (location === "")
            return;
        stale = false;
        request(pathOf(location), true);
    }
    function request(path, force) {
        if (wanted !== "")
            awaited = path;
        // The root listing is the status probe of the service: a forced one must not be dropped.
        if (force && path === service.rootPath)
            service.refresh(true);
        else
            service.requestFolder(path, force);
    }
    function fail(message) {
        const target = wanted;
        wanted = "";
        awaited = "";
        failed(target, message);
    }

    function advance() {
        if (wanted === "")
            return;
        if (!available) {
            fail("Proton Drive is unavailable on this computer");
            return;
        }
        if (wanted.startsWith(scheme + "?")) {
            let target = home;
            for (const name of wanted.slice(scheme.length + 1).split("/").map(decodeURIComponent)) {
                const nodes = service.folders[pathOf(target)];
                if (nodes === undefined) {
                    request(pathOf(target), false);
                    return;
                }
                const node = nodes.find(item => item.directory && item.label === name);
                if (!node) {
                    fail("No folder named " + name);
                    return;
                }
                target = reference(node);
            }
            wanted = target;
        }
        const path = pathOf(wanted);
        if (service.folders[path] === undefined) {
            request(path, false);
            return;
        }
        const target = wanted;
        wanted = "";
        awaited = "";
        stale = false;
        if (location !== target) {
            entries = [];
            shownNodes = null;
        }
        location = target;
        rebuild();
        arrived(target);
        service.requestFolder(path, false);     // Refreshes it if the cache is old.
    }

    function rebuild() {
        if (location === "")
            return;
        // The service replaces the listing of a folder only when its content changes.
        const nodes = service.folders[pathOf(location)];
        if (nodes === shownNodes)
            return;
        shownNodes = nodes;
        entries = (nodes ?? []).map(node => ({
            id: reference(node), name: node.label, dir: node.directory, size: node.size,
            modified: node.modified ? new Date(node.modified) : null, link: ""
        }));
    }

    function open(ids) { jobs.start({ op: "open", sources: ids }, "Downloading a temporary copy…", true); }
    function copy(ids, cut) { jobs.start({ op: "clip", sources: ids, cut: cut }, "", false); }
    function paste() { jobs.start({ op: "paste", target: location }, "Pasting…", true); }
    function drop(urls, id, move) {
        jobs.start({ op: "drop", urls: urls.map(String), target: id || location, move: move },
            "Transferring…", true);
    }
    function createFolder(name) {
        jobs.start({ op: "mkdir", target: location, name: name }, "Creating the folder…", true);
    }
    function rename(id, name) {
        jobs.start({ op: "rename", sources: [id], target: location, name: name }, "Renaming…", true);
    }
    function trash(ids) { jobs.start({ op: "trash", sources: ids }, "Moving to the Drive trash…", true); }
    function download(ids) {
        const folder = String(StandardPaths.writableLocation(StandardPaths.DownloadLocation));
        jobs.start({ op: "copy", sources: ids, policy: "keep", notify: true,
            target: decodeURIComponent(folder.replace(/^file:\/\//, "")) }, "Downloading…", true);
    }

    property Connections listings: Connections {
        target: provider.service
        function onFolderFinished(path, success) {
            if (provider.wanted !== "") {
                // The failed refresh of another folder says nothing about this navigation.
                if (success)
                    Qt.callLater(provider.advance);
                else if (path === provider.awaited)
                    provider.fail(provider.service.ready ? "The folder could not be loaded"
                        : provider.service.summary);
            } else if (path === provider.pathOf(provider.location)) {
                provider.stale = !success;
            }
        }
        function onFoldersChanged() { provider.rebuild(); }
    }

    property Connections operations: Connections {
        target: provider.jobs
        function onChanged(drive) {
            if (!drive || provider.location === "")
                return;
            provider.service.updatedAt = ({});      // Other folders reload when visited.
            provider.request(provider.pathOf(provider.location), true);
        }
    }
}
