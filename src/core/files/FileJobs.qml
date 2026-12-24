pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "../paths"
import "../ui/FileTypes.js" as Types

// Runs files.py once per operation. One instance per session: an operation and a pending
// conflict survive the closing of the panel. A long operation runs detached from the shell
// (journal.py): here it is only followed, and found again after a reload or a restart.
QtObject {
    id: jobs

    readonly property string script: Quickshell.shellPath("src/core/files/files.py")
    // Records of long operations: kept on disk, or in the runtime directory if the disk is full.
    // The runtime folder stays the one of the dotfiles: its running.lock allows one long file
    // operation at a time across the Workbench and the bar. See docs/quarto-workbench.md.
    readonly property var journal: [Paths.stateDir + "/files/operations",
        (Quickshell.env("XDG_RUNTIME_DIR") || Paths.cacheDir) + "/dotfiles/files-operations"]
    property var current: null          // The process following the long operation.
    readonly property bool busy: current !== null
    property string message: ""
    // Failures still to be read: { job, text, kept }. `kept` ones wait to be dismissed.
    property var reports: []
    readonly property string error: reports.map(report => report.text).join(" · ")
    property string notice: ""
    property string driveCli: ""        // Given by the Drive service.
    property var conflicts: []
    property var pending: null          // Request waiting for the conflict answer.
    property string pendingJob: ""

    signal changed(bool drive)     // Files may differ; `drive` unless Proton Drive was left alone.

    function helper(...values) {
        return ["python3", "-IB", script, ...values];
    }

    // `long` operations are exclusive and cancellable; the others run beside them.
    function start(request, label, long) {
        if (long && (busy || pending)) {
            report("", "Another file operation is in progress", false);
            return false;
        }
        const values = Object.assign({ cli: driveCli, cache: Paths.cacheDir + "/files" }, request);
        if (long) {
            acknowledge(false);
            notice = "";
            values.job = Date.now().toString(36) + "-" + Math.floor(Math.random() * 1e9).toString(36);
            values.journal = journal;
            values.label = label;
            message = label;
        }
        const process = worker.createObject(jobs,
            { request: values, job: long ? values.job : "", long: long, command: helper("run") });
        if (long)
            current = process;
        process.running = true;
        return true;
    }

    // Follow a recorded operation that this shell did not start.
    function adopt(job) {
        if (current?.job === job.id)
            return;
        const long = job.running && !current;
        const process = worker.createObject(jobs,
            { job: job.id, long: long, command: helper("follow", job.id, ...journal) });
        if (long) {
            current = process;
            message = job.label;
        }
        process.running = true;
    }

    // Stopping the follower would not stop the operation: ask its worker.
    function cancel() {
        if (current)
            Quickshell.execDetached(helper("cancel", current.job, ...journal));
        if (pendingJob)
            forget(pendingJob);
        pending = null;
        pendingJob = "";
        conflicts = [];
    }

    function resolve(policy) {
        const request = pending;
        if (!request)
            return;
        forget(pendingJob);
        pending = null;
        pendingJob = "";
        conflicts = [];
        start(Object.assign({}, request, { policy: policy }),
            request.op === "move" ? "Moving…" : "Copying…", true);
    }

    function report(job, text, kept) {
        reports = reports.filter(item => job ? item.job !== job : item.text !== text)
            .concat([{ job: job, text: text, kept: kept }]);
    }
    function forget(job) {
        Quickshell.execDetached(helper("ack", job, ...journal));
    }
    function acknowledge(all) {
        for (const item of reports) {
            if (item.job && (all || !item.kept))
                forget(item.job);
        }
        reports = all ? [] : reports.filter(item => item.kept);
    }
    function dismiss() {
        acknowledge(true);
        notice = "";
    }

    function finish(process, result) {
        if (process === current) {
            current = null;
            message = "";
        }
        if (result.conflicts) {
            if (!pending) {
                pending = result.request;
                pendingJob = process.job;
                conflicts = result.conflicts;
            }
            return;
        }
        const errors = result.errors || [];
        const shown = result.interrupted ? errors : errors.slice(0, 3);
        const text = errors.length ? shown.join(" · ") + (errors.length > shown.length ? " · …" : "")
            : result.cancelled ? "Cancelled" : "";
        if (text)
            report(process.job, text, result.interrupted === true);
        else if (process.job)
            forget(process.job);
        if (process.long || result.notice)
            notice = result.notice || "";
        // An interrupted operation says nothing: assume it reached Drive.
        changed(result.drive !== false);
    }

    // Off for a host that must not follow the operations another panel started.
    property bool adopting: true
    property Process discovery: Process {
        running: jobs.adopting
        command: jobs.helper("jobs", ...jobs.journal)
        stdout: SplitParser {
            onRead: line => {
                try {
                    JSON.parse(line).jobs.forEach(job => jobs.adopt(job));
                } catch (_) {
                    jobs.report("", "Past file operations could not be read", false);
                }
            }
        }
    }

    property Component worker: Component {
        Process {
            id: process
            property var request: null
            property string job: ""
            property bool long: false
            property var result: null

            stdinEnabled: request !== null
            onStarted: {
                if (request !== null)
                    write(JSON.stringify(request) + "\n");
            }
            stdout: SplitParser {
                onRead: line => {
                    try {
                        const value = JSON.parse(line);
                        if (value.result)
                            process.result = value.result;
                        else if (value.progress && process.long)
                            jobs.message = value.progress.name
                                + (value.progress.bytes ? " — " + Types.formatSize(value.progress.bytes) : "…");
                    } catch (_) {
                        process.result = { errors: ["Unreadable answer from the file helper"] };
                    }
                }
            }
            onRunningChanged: {
                if (running)
                    return;
                // Deferred: the last lines of output may still be on their way.
                Qt.callLater(() => {
                    jobs.finish(process, process.result || { errors: ["The file operation stopped"] });
                    process.destroy();
                });
            }
        }
    }
}
