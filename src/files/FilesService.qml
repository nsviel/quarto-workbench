import QtQuick
import Quickshell
import Quickshell.Io
import "../platform"

// What outlives the panel, shared by every browser: stored preferences and running operations.
FilePreferences {
    id: service

    property var drive: null            // The session's ProtonDriveService, if any.
    property bool adopting: true        // Follow the long operations recorded by another shell.
    readonly property FileJobs jobs: FileJobs {
        driveCli: service.drive?.cli ?? ""
        adopting: service.adopting
    }

    // Archive mounts made by the browsers are released once none shows and no operation needs
    // them. dotfiles-archive keeps those that Nemo or another application uses.
    property int panels: 0
    property bool mounted: false
    function tidy() {
        if (mounted && panels === 0 && !jobs.busy && !jobs.pending)
            Quickshell.execDetached([Paths.home + "/.local/bin/dotfiles-archive", "tidy"]);
    }
    onPanelsChanged: Qt.callLater(tidy)
    property Connections operations: Connections {
        target: service.jobs
        function onBusyChanged() { Qt.callLater(service.tidy); }
        function onPendingChanged() { Qt.callLater(service.tidy); }
    }

    // Another process may have stored preferences since they were read.
    function reread() { stateFile.reload(); }

    onSaved: stateFile.setText(JSON.stringify({ location: location, favorites: favorites,
        showHidden: showHidden, sortKey: sortKey, sortReversed: sortReversed }) + "\n")

    property FileView stateFile: FileView {
        path: Paths.quickshellState("files.json")
        blockLoading: true
        atomicWrites: true
        printErrors: false
        onLoaded: {
            try {
                const state = JSON.parse(text());
                if (typeof state.location === "string")
                    service.location = state.location;
                if (Array.isArray(state.favorites))
                    service.favorites = state.favorites.filter(item => typeof item === "string");
                service.showHidden = state.showHidden === true;
                if (["name", "size", "modified"].includes(state.sortKey))
                    service.sortKey = state.sortKey;
                service.sortReversed = state.sortReversed === true;
            } catch (_) {
                // Unreadable preferences leave the defaults in place.
            }
        }
    }
}
