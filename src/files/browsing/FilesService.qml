import QtQuick
import Quickshell.Io
import "../../platform"
import ".."

// What outlives the panel, shared by every browser: stored preferences and running operations.
FilePreferences {
    id: service

    property bool adopting: true        // Follow the long operations recorded by another shell.
    readonly property FileJobs jobs: FileJobs { adopting: service.adopting }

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
                // Folders only: stored locations of another kind are not browsable here.
                if (typeof state.location === "string" && state.location.startsWith("/"))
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
