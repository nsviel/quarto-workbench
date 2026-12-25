pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    property string provider: ""
    property string phase: ""
    property var terminalSession: null
    property var successes: ({claude: 0, codex: 0})
    readonly property bool busy: phase === "browser" || phase === "terminal" || phase === "verifying" || phase === "canceling" || phase === "switching"
    signal terminalRequested(string provider)

    function start(name, terminal = false) {
        if (busy || (name !== "claude" && name !== "codex"))
            return;
        provider = name;
        if (terminal) {
            phase = "terminal";
            terminalRequested(name);
            if (!terminalSession && phase === "terminal")
                fail();
        } else {
            phase = "browser";
            browser.running = true;
        }
    }

    function fail() {
        terminalSession = null;
        phase = "failed";
    }

    function verify() {
        phase = "verifying";
        status.running = true;
    }

    function attachTerminal(name, session) {
        if (phase === "terminal" && provider === name && !terminalSession)
            terminalSession = session;
    }

    function useTerminal(name) {
        if (provider === name && phase === "browser") {
            phase = "switching";
            browser.running = false;
        } else {
            start(name, true);
        }
    }

    function cancel() {
        if (phase === "browser") {
            phase = "canceling";
            browser.running = false;
        }
    }

    function command(action) {
        return ["python3", "-B", Quickshell.shellPath("src/assistant/providers/provider_login.py"), provider, action];
    }

    property Process browser: Process {
        command: ["/usr/bin/timeout", "-k", "3", "600", ...root.command("browser")]
        // Keep the CLI's input open while it waits for the browser callback.
        stdinEnabled: true
        onExited: code => {
            if (root.phase === "switching") {
                root.phase = "";
                Qt.callLater(() => root.start(root.provider, true));
            } else if (root.phase === "canceling")
                root.phase = "";
            else if (code === 0)
                root.verify();
            else
                root.fail();
        }
    }

    property Process status: Process {
        command: root.command("status")
        onExited: code => {
            if (code !== 0) {
                root.fail();
                return;
            }
            root.phase = "ready";
            root.successes = Object.assign({}, root.successes,
                {[root.provider]: root.successes[root.provider] + 1});
        }
    }

    property Connections terminalResult: Connections {
        target: root.terminalSession
        function onFinishedChanged() {
            if (!root.terminalSession?.finished)
                return;
            const code = root.terminalSession.exitCode;
            root.terminalSession = null;
            if (code === 0)
                root.verify();
            else
                root.fail();
        }
    }
}
