import QtQuick
import "../ui/FileTypes.js" as Types

// One browser over local files, archives and Proton Drive: the location says which provider serves.
FileProvider {
    id: sources

    required property LocalFileProvider local
    required property FileProvider remote      // Also tells its `scheme` and `rootName`.
    required property ArchiveProvider archives
    property FileProvider active: local
    property FileProvider pending: null

    function isRemote(target) { return String(target).startsWith(remote.scheme); }
    function of(target) {
        if (isRemote(target))
            return remote;
        // A folder merely named like an archive is handed back to the local provider, and is
        // simply a folder where archives cannot be opened at all.
        if (!local.browseArchives || local.tools.archives === false)
            return local;
        return Types.mountable.test(target) ? archives : local;
    }

    canOpen: active.canOpen
    canCopy: active.canCopy
    canPaste: active.canPaste
    canCreateFolder: active.canCreateFolder
    canCreateFile: active.canCreateFile
    tools: active.tools
    canRename: active.canRename
    canTrash: active.canTrash
    canDrag: active.canDrag
    canDownload: active.canDownload
    canFavorite: active.canFavorite
    notice: active.notice
    space: active.space
    location: active.location
    entries: active.entries
    loading: (pending ?? active).loading
    home: local.home
    places: local.places.concat(remote.places)
    jobs: local.jobs
    cancellable: pending !== null && pending.cancellable

    function go(target) {
        const next = of(target);
        if (pending && pending !== next)
            pending.cancel();
        pending = next;
        next.go(target);
    }
    function cancel() {
        pending?.cancel();
        pending = null;
    }
    function refresh() { active.refresh(); }
    function parentOf(target) { return of(target).parentOf(target); }
    function labelOf(target) { return of(target).labelOf(target); }
    function displayPath(target) { return of(target).displayPath(target); }
    // Parents of an archive path are local folders: each step asks the provider that serves it.
    function trail(target) { return of(target) === remote ? remote.trail(target) : walk(target); }
    function resolve(text) {
        if (text === remote.rootName || text.startsWith(remote.rootName + "/")
                || (active === remote && !text.startsWith("/") && !text.startsWith("~")))
            return remote.resolve(text.startsWith(remote.rootName) ? text : displayPath(location) + "/" + text);
        if (active === archives && !text.startsWith("/") && !text.startsWith("~") && !text.startsWith("file:"))
            return local.resolve(location + "/" + text);
        return local.resolve(text);
    }
    function urlFor(id) { return active.urlFor(id); }
    function acceptsDrop(target) {
        return isRemote(target) ? remote.acceptsDrop(target) : local.acceptsDrop(target);
    }
    function dragged(ids) { active.dragged(ids); }

    function open(ids) { active.open(ids); }
    function copy(ids, cut) { active.copy(ids, cut); }
    function paste() { active.paste(); }
    // Drop targets are writable: Drive or local, even when the archive is shown.
    function drop(urls, id, move) {
        (!id ? active : isRemote(id) ? remote : local).drop(urls, id, move);
    }
    function createFolder(name) { active.createFolder(name); }
    function createFile(name) { active.createFile(name); }
    function diskPath(target) { return active.diskPath(target); }
    function pathText(target) { return active.pathText(target); }
    function rename(id, name) { active.rename(id, name); }
    function trash(ids) { active.trash(ids); }
    function download(ids) { active.download(ids); }

    // A provider refreshing in the background must not take the view back.
    function reached(source, target) {
        if (source !== (pending ?? active))
            return;
        pending = null;
        active = source;
        arrived(target);
    }
    function refused(source, target, message) {
        if (source !== (pending ?? active))
            return;
        pending = null;
        failed(target, message);
    }

    property Connections fromLocal: Connections {
        target: sources.local
        function onArrived(target) { sources.reached(sources.local, target); }
        function onFailed(target, message) { sources.refused(sources.local, target, message); }
    }
    property Connections fromArchives: Connections {
        target: sources.archives
        function onArrived(target) { sources.reached(sources.archives, target); }
        function onFailed(target, message) { sources.refused(sources.archives, target, message); }
        function onHandOver(target) {
            if (sources.pending === sources.archives) {
                sources.pending = sources.local;
                sources.local.go(target);
            }
        }
    }
    property Connections fromRemote: Connections {
        target: sources.remote
        function onArrived(target) { sources.reached(sources.remote, target); }
        function onFailed(target, message) { sources.refused(sources.remote, target, message); }
    }
}
