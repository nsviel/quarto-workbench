pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import "src/core/files"

// Harness of robustness.py: providers and navigation without any window.
ShellRoot {
    id: shell

    readonly property string data: Quickshell.env("TEST_DATA")
    readonly property string phase: Quickshell.env("PHASE")
    property var queue: []
    property var waiting: null
    property double since: 0
    property var requests: []
    property var failures: []

    function observe(id, observed, detail) { console.log("OBSERVE", id, observed ? "yes" : "no", detail); }
    function then(action, until, timeout) { queue.push({ action: action, until: until || null, timeout: timeout || 5000 }); }
    function sleep(ms) { then(() => {}, () => Date.now() - since >= ms, ms + 1000); }
    function idle() { return !jobs.busy && !sources.loading; }
    function uid(n) { return ("u" + n).padEnd(22, "x") + "~" + "y".repeat(22); }

    PersistentProperties {
        id: kept
        reloadableId: "audit"
        property bool started: false
    }
    FileJobs { id: jobs }
    QtObject {
        id: drive
        property bool monitoring: true
        property string state: "ready"
        property bool ready: true
        property string summary: ""
        property string rootPath: "/my-files"
        property var folders: ({})
        property var updatedAt: ({})
        signal folderFinished(string path, bool success)
        function requestFolder(path, force) { shell.requests.push([path, force === true]); }
        function refresh(force) { shell.requests.push([rootPath, force === true]); }
    }
    LocalFileProvider { id: local; jobs: jobs }
    ProtonDriveProvider { id: remote; jobs: jobs; service: drive; onFailed: (target, message) => shell.failures.push(message) }
    ArchiveProvider { id: archives; jobs: jobs }
    SourcesProvider { id: sources; local: local; remote: remote; archives: archives }
    FileNavigation { id: navigation; provider: sources }

    // Two panels as FilesModule wires them: one preferences object.
    FilePreferences { id: shared }
    FileNavigation { id: first; provider: sources; preferences: shared }
    FileNavigation { id: second; provider: sources; preferences: shared }

    Component { id: transientProvider; ArchiveProvider { jobs: jobs } }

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
        if (phase === "without-tool") {
            // A folder merely named like an archive, where dotfiles-archive is not installed.
            then(() => navigation.go(data), () => sources.location === data);
            then(() => navigation.go(data + "/old.zip"));
            sleep(4000);
            then(() => observe("R8", sources.location !== data + "/old.zip",
                "plain folder named old.zip without dotfiles-archive cannot be entered: error='" + navigation.error + "'"));
            return;
        }
        // Proton Drive: a background refresh of another folder fails during a navigation.
        const node = (n, directory) => ({ label: "n" + n, path: "/my-files/" + uid(n), directory: directory, size: 1, modified: "" });
        then(() => { drive.folders = { "/my-files": [node(1, true)] }; navigation.go(remote.home); }, () => sources.location === remote.home);
        then(() => navigation.go(remote.reference(node(1, true))), () => shell.requests.length > 0);
        then(() => drive.folderFinished("/my-files/" + uid(99), false));
        then(() => observe("R4", shell.failures.length === 1, "failure of an unrelated Drive folder aborts the navigation: '"
            + shell.failures.join(",") + "'"));
        // Back on this computer, a local operation still asks Drive.
        then(() => navigation.go(data + "/work"), () => sources.location === data + "/work");
        then(() => { shell.requests = []; drive.updatedAt = { "/my-files": 1 }; navigation.go(data + "/work"); }, idle);
        then(() => jobs.start({ op: "mkdir", target: data + "/work", name: "n" }, "", false), () => jobs.busy === false);
        sleep(1000);
        then(() => observe("P2", shell.requests.length > 0, "local mkdir after visiting Drive: " + shell.requests.length
            + " forced Drive listing(s), cache dates reset=" + (Object.keys(drive.updatedAt).length === 0)));
        // A trashed name that reappears comes back selected.
        then(() => navigation.go(data + "/selection"), () => sources.location === data + "/selection" && navigation.visible.length === 1);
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
        then(() => navigation.go(data + "/gone"), () => sources.location === data + "/gone" && navigation.visible.length === 1);
        then(() => Quickshell.execDetached(["rm", "-r", data + "/gone"]));
        sleep(3000);
        then(() => observe("R6", sources.location === data + "/gone", "current folder removed: location kept=" + (sources.location === data + "/gone")
            + " rows=" + navigation.visible.length + " first=" + (navigation.visible[0]?.name ?? "-") + " error='" + navigation.error + "'"));
        // Two panels, one per screen, both open: the second toggle drops the first favorite.
        then(() => navigation.go(data), () => sources.location === data);
        then(() => first.toggleFavorite());
        then(() => navigation.go(data + "/work"), () => sources.location === data + "/work");
        then(() => second.toggleFavorite());
        then(() => navigation.go(data + "/selection"), () => sources.location === data + "/selection");
        then(() => first.toggleFavorite());
        then(() => observe("R11", shared.favorites.length !== 3 || first.favorites !== second.favorites, "two open panels add three favorites in turn: "
            + shared.favorites.length + " kept"));
        // Drive listing of 20 000 entries and 200 folders of 100: pure costs on the interface thread.
        then(() => {
            const folders = {}, root = [];
            for (let n = 0; n < 200; n++) {
                root.push(node(n + 1000, true));
                folders["/my-files/" + uid(n + 1000)] = Array.from({ length: 100 }, (_, k) => node(100000 + n * 100 + k, k < 10));
            }
            for (let n = 0; n < 20000; n++)
                root.push(node(n + 5000, false));
            folders["/my-files"] = root;
            drive.folders = folders;
            navigation.go(remote.home);
        }, () => sources.location === remote.home && navigation.visible.length === 20200, 30000);
        then(() => {
            let t = Date.now(); remote.rebuild(); const rebuild = Date.now() - t;
            t = Date.now(); remote.trail(remote.home); const trail = Date.now() - t;
            t = Date.now(); drive.folders = Object.assign({}, drive.folders, { "/my-files/other": [] }); const other = Date.now() - t;
            console.log("OBSERVE", "P1", "yes", "Drive 20200 rows, 22200 cached nodes: rebuild=" + rebuild + "ms trail=" + trail
                + "ms unrelated_folder_update=" + other + "ms");
        });
        // The panel closes while an archive is being attached.
        then(() => {
            const provider = transientProvider.createObject(shell);
            provider.go(data + "/archive.tar");
            then(() => provider.destroy());
            sleep(3000);
        });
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
