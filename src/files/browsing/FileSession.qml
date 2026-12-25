import QtQuick
import ".."

// One browser's state: its provider and its navigation. A host shows navigation in a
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
    readonly property FileNavigation navigation: FileNavigation {
        provider: session.local
        preferences: session.preferences
    }

    readonly property LocalFileProvider local: LocalFileProvider { jobs: session.service.jobs }

    property Connections arrivals: Connections {
        target: session.local
        function onArrived(location) {
            if (session.remember)
                session.preferences.save({ location: location });
        }
    }

    Component.onCompleted: navigation.go(start || preferences.location || local.home)
}
