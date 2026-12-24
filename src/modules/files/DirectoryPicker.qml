pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../core/files"
import "../../core/ui" as Shared

// A FileBrowser that answers a caller with a folder: the one shown when Open is pressed.
// Its navigation starts at `start` and dies with it. It reads the stored preferences and
// never writes them, so that the other browsers are left as they are. The host places it,
// and destroys it on either signal.
FocusScope {
    id: picker

    required property FilesService service
    property string start: ""
    // The folder shown, as a path programs can use; "" while there is none.
    readonly property string directory: session.sources.diskPath(session.sources.location)

    signal accepted(string directory)
    signal canceled()

    focus: true
    Keys.onEscapePressed: canceled()

    Component.onCompleted: {
        service.reread();
        browser.focusList();
    }

    FileSession {
        id: session
        service: picker.service
        start: picker.start
        remember: false
        mountArchives: false    // No folder to answer with inside one.
        preferences: FilePreferences {
            favorites: picker.service.favorites
            showHidden: picker.service.showHidden
            sortKey: picker.service.sortKey
            sortReversed: picker.service.sortReversed
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Shared.Config.compactSpacing

        FileBrowser {
            id: browser
            Layout.fillWidth: true
            Layout.fillHeight: true
            navigation: session.navigation
            editableFavorites: false
            onCloseRequested: picker.canceled()
        }
        Shared.Separator {
            Layout.fillWidth: true
            Layout.preferredHeight: Shared.Config.borderWidth
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing

            Item { Layout.fillWidth: true }
            Shared.PopupActionButton {
                text: "Cancel"
                quiet: true
                compact: true
                onClicked: picker.canceled()
            }
            Shared.PopupActionButton {
                text: "Open"
                primary: true
                compact: true
                enabled: picker.directory !== ""
                onClicked: picker.accepted(picker.directory)
            }
        }
    }
}
