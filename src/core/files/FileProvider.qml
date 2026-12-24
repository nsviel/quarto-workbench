import QtQuick

// Contract between FileNavigation / FileBrowser and a source of files. A provider overrides
// what its capabilities announce; everything else stays a no-op and is never offered.
//
// A location is an opaque string owned by the provider. An entry is
// { id, name, dir, size, modified (Date or null), link: "" | "link" | "broken", container, mime }.
// `mime` is optional. Places are { label, location, kind }, with a FileIcon kind.
// A `container` is a file entered like a folder, such as an archive.
QtObject {
    // Each flag makes the matching action visible in the browser.
    property bool canOpen: false
    property bool canCopy: false        // copy, cut
    property bool canPaste: false       // paste, drop into the current location
    property bool canCreateFolder: false
    property bool canCreateFile: false
    property var tools: ({})            // Programs found on this computer, for ContextActions.
    property bool canRename: false
    property bool canTrash: false
    property bool canDrag: false        // urlFor() gives a URL a drop understands
    property bool canDownload: false    // permanent local copy of remote files
    property bool canFavorite: false
    property string space: ""           // What the location is in: "" (local), "archive" or "remote".
    property bool cancellable: false    // The go() under way can be cancelled.
    property string notice: ""          // State worth telling, not an error of an operation.

    property string location: ""
    property var entries: []
    property bool loading: false
    property string home: ""
    property var places: []             // [{ label, location }]

    // Runs the operations and owns their state: progress, errors, conflicts. Null for a
    // provider that offers none.
    property FileJobs jobs: null

    signal arrived(string location)
    signal failed(string location, string message)

    // Answer with arrived() or failed(); `location` only changes on success.
    function go(target) {}
    function refresh() {}
    function cancel() {}
    // Whether a drop on this location, such as a place, can be taken.
    function acceptsDrop(target) { return canPaste; }
    // Another application took these entries by drag and drop.
    function dragged(ids) {}
    // Parents and names of a path; a provider with other locations overrides both.
    function parentOf(target) { return target.slice(0, target.lastIndexOf("/")) || "/"; }
    // Turn what the user typed into a location.
    function resolve(text) { return text; }
    function labelOf(target) { return target.slice(target.lastIndexOf("/") + 1) || "/"; }
    // What the path field shows for a location.
    function displayPath(target) { return target; }

    function open(ids) {}
    function copy(ids, cut) {}
    function paste() {}
    // [{ label, location }] from the root to `target`, along the logical parents.
    function trail(target) { return walk(target); }
    function walk(target) {
        const result = [];
        for (let at = target; at !== "" && result.length < 256; ) {
            result.unshift({ label: labelOf(at), location: at });
            const parent = parentOf(at);
            if (parent === at)
                break;
            at = parent;
        }
        return result;
    }
    // Drop of file URLs on the current location, or on the folder entry `id`.
    function drop(urls, id, move) {}
    function createFolder(name) {}
    function createFile(name) {}
    // The path a program of this computer can use, or "".
    function diskPath(target) { return ""; }
    // The path worth copying as text, or "".
    function pathText(target) { return ""; }
    function rename(id, name) {}
    function trash(ids) {}
    function download(ids) {}
    function urlFor(id) { return ""; }
}
