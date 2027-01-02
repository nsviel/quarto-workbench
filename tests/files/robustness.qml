pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import "src/files"

// Harness of robustness.py: provider and navigation without any window.
ShellRoot {
    id: shell

    readonly property string data: Quickshell.env("TEST_DATA")
    readonly property string phase: Quickshell.env("PHASE")
    property var queue: []
    property var waiting: null
    property double since: 0

    function observe(id, observed, detail) { console.log("OBSERVE", id, observed ? "yes" : "no", detail); }
    function then(action, until, timeout) { queue.push({ action: action, until: until || null, timeout: timeout || 5000 }); }
    function sleep(ms) { then(() => {}, () => Date.now() - since >= ms, ms + 1000); }
    PersistentProperties {
        id: kept
        reloadableId: "audit"
        property bool started: false
    }
    FileJobs { id: jobs }
    LocalFileProvider { id: local; jobs: jobs }
    FileNavigation { id: navigation; provider: local }

    // Two panels as FilesModule wires them: one preferences object.
    FilePreferences { id: shared }
    FileNavigation { id: first; provider: local; preferences: shared }
    FileNavigation { id: second; provider: local; preferences: shared }

    function scenarios() {
        if (phase === "copy") {
            // `kept` survives a reload, so that the reloaded shell starts no second copy.
            then(() => {}, () => Date.now() - since >= 300, 1000);
            then(() => {
                if (kept.started) {
                    console.log("RELOADED busy=" + jobs.busy);
                    return;
                }
                kept.started = true;
                jobs.start({ op: "copy", sources: [data + "/big"], target: data + "/into" }, "Copying…", true);
                console.log("COPYING");
            });
            sleep(60000);
            return;
        }
        // A trashed name that reappears comes back selected.
        then(() => navigation.go(data + "/selection"), () => local.location === data + "/selection" && navigation.visible.length === 1);
        then(() => navigation.select(0, false, false));
        then(() => Quickshell.execDetached(["rm", data + "/selection/a.txt"]), () => navigation.visible.length === 0);
        then(() => Quickshell.execDetached(["touch", data + "/selection/a.txt"]), () => navigation.visible.length === 1);
        sleep(300);
        then(() => observe("R10", navigation.selection.length === 1, "a removed then recreated name is selected again: "
            + navigation.selection.length + " selected"));
        // A short operation erases the report of the long one that just failed.
        then(() => jobs.start({ op: "copy", sources: [data + "/archive.tar"], target: data + "/missing" }, "Copying…", true),
            () => !jobs.busy && jobs.error !== "");
        then(() => jobs.start({ op: "text", lines: ["x"] }, "", false));
        then(() => observe("R7", jobs.error === "", "Copy path right after a failed copy clears its error"));
        // The shown folder is removed by another program.
        then(() => navigation.go(data + "/gone"), () => local.location === data + "/gone" && navigation.visible.length === 1);
        then(() => Quickshell.execDetached(["rm", "-r", data + "/gone"]));
        sleep(3000);
        then(() => observe("R6", local.location === data + "/gone", "current folder removed: location kept=" + (local.location === data + "/gone")
            + " rows=" + navigation.visible.length + " first=" + (navigation.visible[0]?.name ?? "-") + " error='" + navigation.error + "'"));
        // Two panels, one per screen, both open: the second toggle drops the first favorite.
        then(() => navigation.go(data), () => local.location === data);
        then(() => first.toggleFavorite());
        then(() => navigation.go(data + "/work"), () => local.location === data + "/work");
        then(() => second.toggleFavorite());
        then(() => navigation.go(data + "/selection"), () => local.location === data + "/selection");
        then(() => first.toggleFavorite());
        then(() => observe("R11", shared.favorites.length !== 3 || first.favorites !== second.favorites, "two open panels add three favorites in turn: "
            + shared.favorites.length + " kept"));
    }

    Component.onCompleted: scenarios()
    Timer {
        interval: 10
        repeat: true
        running: true
        onTriggered: {
            const current = shell.waiting;
            if (!current) {
                if (!shell.queue.length) {
                    Qt.quit();
                    return;
                }
                const next = shell.queue.shift();
                shell.since = Date.now();
                shell.waiting = next;
                next.action();
                return;
            }
            if (!current.until || current.until())
                shell.waiting = null;
            else if (Date.now() - shell.since > current.timeout) {
                console.log("ERROR timeout in", current.action.toString());
                shell.waiting = null;
            }
        }
    }
}
