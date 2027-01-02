pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io
import "../../platform"

// Conversation text and view preferences only. Provider credentials, request payloads,
// document caches and write proposals stay in their respective live services.
Item {
    id: root
    visible: false

    property var groups: ({})
    property string mode: "project"
    property bool loaded: false
    property bool available: false

    function load() {
        if (loaded || !available)
            return;
        try {
            const text = file.text();
            if (text) {
                const data = JSON.parse(text);
                if (data?.version !== 1)
                    throw new Error("Unsupported conversation file version.");
                groups = data.groups || {};
                mode = data.mode === "extensions" ? "extensions" : "project";
            }
        } catch (error) {
            console.warn("Could not read Assistant conversations:", error);
            return;
        }
        loaded = true;
    }

    function update(identity, state) {
        if (!identity || !loaded || !available)
            return;
        groups = Object.assign({}, groups, {[identity]: state});
        save.restart();
    }

    function flush() {
        if (!loaded || !available || !save.running)
            return;
        save.stop();
        file.setText(JSON.stringify({version: 1, mode, groups}));
    }

    onModeChanged: if (loaded && available) save.restart()
    Component.onDestruction: flush()

    Timer {
        id: save
        interval: 300
        onTriggered: if (root.available) file.setText(JSON.stringify({version: 1, mode: root.mode, groups: root.groups}))
    }

    FileView {
        id: file
        path: root.available ? Paths.quickshellState("workbench/assistant-sessions.json") : ""
        blockLoading: true
        atomicWrites: true
        blockWrites: true
        printErrors: false
    }
}
