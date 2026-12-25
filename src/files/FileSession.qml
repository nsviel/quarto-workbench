import QtQuick

// One browser's state: its providers and its navigation. A host shows navigation in a
// FileBrowser and creates one session per browser; what is shared between browsers or
// outlives them belongs to the FilesService.
// By default a session reads and remembers the stored preferences; a browser opened for one
// task gives its own preferences, its start location and `remember: false`.
QtObject {
    id: session

    required property FilesService service
    property FilePreferences preferences: service
    property string start: ""           // Where to open; else the last location shown.
    property bool remember: true        // Save the location shown, to open there next time.
    property bool mountArchives: true   // Else archives are plain files.
    readonly property FileNavigation navigation: FileNavigation {
        provider: sources
        preferences: session.preferences
    }

    readonly property LocalFileProvider local: LocalFileProvider {
        jobs: session.service.jobs
        browseArchives: session.mountArchives
    }
    readonly property ProtonDriveProvider remote: ProtonDriveProvider {
        jobs: session.service.jobs
        service: session.service.drive
    }
    readonly property ArchiveProvider archives: ArchiveProvider {
        jobs: session.service.jobs
        onMounted: session.service.mounted = true
    }
    readonly property SourcesProvider sources: SourcesProvider {
        local: session.local
        remote: session.remote
        archives: session.archives
    }

    property Connections arrivals: Connections {
        target: session.sources
        // Only the root of Drive is remembered: no node identifier is stored.
        function onArrived(location) {
            if (session.remember)
                session.preferences.save({ location: session.sources.of(location) === session.remote
                    ? session.remote.home : location });
        }
    }

    Component.onCompleted: {
        service.panels++;
        navigation.go(start || preferences.location || local.home);
    }
    Component.onDestruction: service.panels--
}
