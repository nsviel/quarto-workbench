pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "../platform"

// Archives browsed as folders, read-only. A location is the logical path, such as
// /home/me/Archive.zip/Documents. dotfiles-archive (shared with Nemo) mounts and unmounts;
// a LocalFileProvider lists the mount point, which is never shown.
FileProvider {
    id: provider

    required jobs
    readonly property string tool: Paths.home + "/.local/bin/dotfiles-archive"
    readonly property LocalFileProvider lister: LocalFileProvider { jobs: provider.jobs }

    property string archive: ""         // Logical path and mount point of the archive shown.
    property string mountpoint: ""
    property var pending: null          // { target, archive, mountpoint } being listed.
    property var attaching: null        // The dotfiles-archive process of the latest go().
    property string warning: ""

    signal handOver(string target)      // The path only has folders named like archives.
    signal mounted()

    tools: lister.tools
    space: location === "" ? "" : "archive"
    canOpen: location !== "" && lister.canOpen
    canCopy: location !== "" && lister.canCopy
    canDrag: true
    loading: attaching !== null || pending !== null
    cancellable: attaching !== null
    notice: location === "" ? "" : warning || "Read-only archive"

    function real(id) { return mountpoint + id.slice(archive.length); }
    function urlFor(id) { return lister.urlFor(real(id)); }
    function pathText(target) { return target; }    // The logical path; the mount stays hidden.

    function go(target) {
        cancel();
        attaching = attachment.createObject(provider, { target: target });
        attaching.running = true;
    }
    function refresh() {
        // Never supersede a navigation under way.
        if (location !== "" && !attaching && !pending)
            go(location);
    }
    // The superseded process cleans up after itself; only its answer is ignored.
    function cancel() {
        if (attaching)
            attaching.signal(15);
        attaching = null;
        pending = null;
    }

    function attached(process, answer) {
        if (process !== attaching)
            return;
        attaching = null;
        const target = process.target;
        if (answer?.directory) {
            handOver(target);
        } else if (!answer || answer.error) {
            failed(target, answer ? answer.error : "The archive could not be opened");
        } else {
            warning = answer.warning;
            pending = { target: target, archive: answer.archive, mountpoint: answer.mountpoint };
            mounted();
            lister.go(answer.mountpoint + target.slice(answer.archive.length));
        }
    }

    function rebuild() {
        // The lister may already be heading elsewhere, or a navigation was cancelled.
        if (location === "" || lister.location !== real(location))
            return;
        entries = lister.entries.map(entry => ({
            id: archive + entry.id.slice(mountpoint.length), name: entry.name, dir: entry.dir,
            size: entry.size, modified: entry.modified, link: entry.link
        }));
    }

    // Another application reads from the mount: it must outlive the panel.
    function keep() { Quickshell.execDetached([tool, "keep", archive]); }
    function open(ids) {
        keep();
        jobs.start({ op: "open", sources: ids.map(real) }, "", false);
    }
    function dragged(ids) { keep(); }
    function copy(ids, cut) {
        if (!cut)
            jobs.start({ op: "clip", sources: ids.map(real), cut: false }, "", false);
    }

    property Connections listing: Connections {
        target: provider.lister
        function onEntriesChanged() { provider.rebuild(); }
        function onArrived(path) {
            const next = provider.pending;
            if (!next)
                return;
            provider.pending = null;
            provider.archive = next.archive;
            provider.mountpoint = next.mountpoint;
            // Arriving again where one is changes nothing: the lister reports its changes.
            if (provider.location !== next.target) {
                provider.entries = [];
                provider.location = next.target;
                provider.rebuild();
            }
            provider.arrived(next.target);
        }
        function onFailed(path, message) {
            const next = provider.pending;
            if (!next)
                return;
            provider.pending = null;
            provider.failed(next.target, message);
        }
    }

    property Component attachment: Component {
        Process {
            id: process
            required property string target
            property var answer: null
            command: [provider.tool, "attach", target]
            stdout: SplitParser {
                onRead: line => {
                    try {
                        process.answer = JSON.parse(line);
                    } catch (_) {
                        // Anything else is not the answer.
                    }
                }
            }
            onRunningChanged: {
                if (running)
                    return;
                Qt.callLater(() => {
                    provider.attached(process, process.answer);
                    process.destroy();
                });
            }
        }
    }
}
