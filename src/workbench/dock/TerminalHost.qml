import QtQuick
import "../../terminal"

// The session terminal service with its viewport. Loaded on first use: without the built backend
// only the terminal tabs are unavailable.
Item {
    id: root

    property alias service: terminals
    property string directory: ""
    // The service closes its owner with the last session; the dock then leaves the terminal tabs.
    property bool open: true
    signal emptied()

    onOpenChanged: {
        if (!open) {
            open = true;
            emptied();
        }
    }

    function create() {
        if (terminals.sessions.length === 0)
            terminals.open(root, viewport);
        else
            terminals.create();
    }

    function signIn(provider) {
        return terminals.openProviderLogin(root, viewport, provider);
    }

    TerminalService {
        id: terminals
        localDirectory: root.directory
    }

    Item {
        id: viewport
        anchors.fill: parent
        clip: true
    }
}
