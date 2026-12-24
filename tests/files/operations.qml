pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import "src/core/files"

// Harness of test_operations.py: the job layer across reloads and restarts, without a window.
ShellRoot {
    id: shell

    readonly property string data: Quickshell.env("TEST_DATA")
    property string shown: ""

    // Survives a reload, not a restart: only the first generation starts the copy.
    PersistentProperties {
        id: kept
        reloadableId: "operations"
        property bool started: false
    }
    FileJobs { id: jobs }

    Timer {
        interval: 100
        repeat: true
        running: true
        onTriggered: {
            const state = "STATE busy=" + jobs.busy + " pending=" + (jobs.pending !== null)
                + " error='" + jobs.error + "'";
            if (state !== shell.shown)
                console.log(state);
            shell.shown = state;
        }
    }
    Timer {
        interval: 500
        running: true
        onTriggered: {
            const action = Quickshell.env("ACTION");
            if (kept.started)
                return;
            kept.started = true;
            if (action === "copy")
                jobs.start({ op: "copy", sources: [shell.data + "/big"], target: shell.data + "/into" },
                    "Copying…", true);
            if (action === "dismiss")
                jobs.dismiss();
            if (action === "cancel")
                jobs.cancel();
        }
    }
}
