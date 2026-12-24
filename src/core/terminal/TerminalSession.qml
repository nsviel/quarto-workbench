pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import QMLTermWidget 2.0

FocusScope {
    id: root

    required property string host
    required property string destination
    required property string machine
    required property string title
    property string customTitle: ""
    property bool maintenance: false
    property bool herdr: false
    property string loginProvider: ""
    property list<string> program
    property string directory: ""
    property bool forwardMouseMotion: false
    readonly property alias terminal: display
    property bool finished: false
    property int exitCode: -1
    property string resultPath: ""

    // QMLTermSession reports completion without an exit code. The local
    // wrapper records the status of the actual command, including SSH errors.
    readonly property bool reportsExit: maintenance || !!loginProvider

    property Process prepareResult: Process {
        command: ["/usr/bin/mktemp", "--", (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/dotfiles-terminal.XXXXXXXXXX"]
        stdout: StdioCollector { id: preparedPath }
        onExited: code => {
            if (code === 0)
                root.resultPath = preparedPath.text.trim();
            session.startShellProgram();
        }
    }

    property FileView resultFile: FileView {
        path: root.resultPath
        blockAllReads: true
        printErrors: false
    }

    property Process removeResult: Process {
        command: ["/usr/bin/rm", "-f", "--", root.resultPath]
    }
    property Item viewport: null
    property bool inputEnabled: false

    // Removing QMLTermWidget's last view closes the PTY. Keep it alive
    // outside the window scene, retaining its last usable grid size.
    focus: inputEnabled
    visible: viewport !== null

    function start() {
        if (reportsExit)
            prepareResult.running = true;
        else
            session.startShellProgram();
    }

    function wrapped(command) {
        if (!reportsExit || !resultPath)
            return command;
        return ["/bin/sh", "-c",
            'result=$1; shift; "$@"; code=$?; printf "%s\\n" "$code" > "$result"; exit "$code"',
            "dotfiles-terminal-result", resultPath].concat(command);
    }

    function argumentsForSession() {
        if (program.length > 0)
            return program;
        if (loginProvider === "protonPass")
            return wrapped([Quickshell.env("HOME") + "/.local/bin/dotfiles-pass", "login"]);
        if (loginProvider === "protonDrive")
            return wrapped([Quickshell.env("HOME") + "/.local/bin/proton-drive", "auth", "login"]);
        if (loginProvider === "protonVpn")
            return wrapped(["/bin/sh", "-c",
                'printf "Proton VPN username: "; IFS= read -r username && [ -n "$username" ] && exec protonvpn signin -- "$username"']);
        if (loginProvider)
            return wrapped(["python3", "-B", Quickshell.shellPath("src/core/ai/provider_login.py"),
                loginProvider, "terminal"]);
        // The same fixed command runs locally or through the target's SSH session.
        // Supervision's confirmation is the only one: Polkit grants this launcher to this account without a prompt.
        // A refusal (126, 127) means the delegation is missing or stale, which a password would not repair.
        const update = '/usr/bin/pkexec --disable-internal-agent /usr/local/libexec/dotfiles-update-start --follow; '
            + 'code=$?; if [ "$code" -eq 64 ]; then '
            + 'echo "Update tracking is not installed on this machine. Deploy Supervision with install.sh." >&2; '
            + 'elif [ "$code" -eq 126 ] || [ "$code" -eq 127 ]; then '
            + 'echo "Polkit refused or could not start the update launcher for this account. Redeploy Supervision with install.sh." >&2; '
            + 'fi; exit "$code"';
        if (!host)
            return wrapped(maintenance ? ["/bin/sh", "-c", update] : ["zsh", "-i"]);
        // A remote maintenance PTY would count as an active work session on the target.
        const ssh = ["ssh", maintenance ? "-T" : "-t"];
        if (maintenance)
            ssh.push("-o", "StrictHostKeyChecking=yes", "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no");
        ssh.push("--", destination);
        if (maintenance)
            ssh.push(update);
        return wrapped(ssh);
    }

    function updateSize() {
        if (viewport && viewport.width > 0 && viewport.height > 0) {
            width = viewport.width;
            height = viewport.height;
        }
    }

    function focusTerminal() {
        if (inputEnabled && viewport)
            display.forceActiveFocus();
    }

    onViewportChanged: {
        parent = viewport;
        updateSize();
        // Rebuild the display from the terminal screen after reattaching it to the scene.
        if (viewport)
            display.updateImage();
    }
    onInputEnabledChanged: {
        if (inputEnabled)
            focusTerminal();
        else
            display.focus = false;
    }

    Connections {
        target: root.viewport
        function onWidthChanged() { root.updateSize(); }
        function onHeightChanged() { root.updateSize(); }
    }

    TransformWatcher {
        id: terminalPosition
        a: root
        b: root.Window.window?.contentItem ?? null
    }

    property rect pixelBounds
    Binding {
        target: root
        property: "pixelBounds"
        when: root.viewport !== null && root.Window.window !== null
        // Detaching a tab keeps the last physical grid and PTY size.
        restoreMode: Binding.RestoreNone
        value: {
            terminalPosition.transform;
            const window = root.Window.window;
            if (!window)
                return root.pixelBounds;

            const scale = window.devicePixelRatio;
            const origin = root.mapToItem(window.contentItem, 0, 0);
            const left = Math.round(origin.x * scale);
            const top = Math.round(origin.y * scale);
            const right = Math.round((origin.x + root.width) * scale);
            const bottom = Math.round((origin.y + root.height) * scale);
            return Qt.rect(left / scale - origin.x, top / scale - origin.y,
                (right - left) / scale, (bottom - top) / scale);
        }
    }

    TerminalView {
        id: display
        x: root.pixelBounds.x
        y: root.pixelBounds.y
        width: root.pixelBounds.width
        height: root.pixelBounds.height
        // Text is antialiased by QPainter. Avoid filtering the painted texture again.
        smooth: false
        inputEnabled: root.inputEnabled
        forwardMouseMotion: root.forwardMouseMotion
        // Changing the painted item's fill invalidates the whole texture when the view returns.
        // updateImage() alone marks only the terminal cells that changed while it was detached.
        fillColor: root.viewport ? "#000000" : "transparent"
        // Kitty's 9 pt at 96 DPI, before scaling by the Qt window's DPR.
        font: Qt.font({
            family: "JetBrainsMono Nerd Font",
            pixelSize: 12,
            weight: Font.Normal,
            hintingPreference: Font.PreferFullHinting
        })
        colorScheme: availableColorSchemes.includes("DotfilesKitty") ? "DotfilesKitty" : "Tango"
        blinkingCursor: false
        // The system module remains usable before the local plugin is built.
        Component.onCompleted: {
            if ("linearTextBlending" in display)
                display["linearTextBlending"] = true;
        }
        session: QMLTermSession {
            id: session
            shellProgram: "/usr/bin/env"
            shellProgramArgs: ["TERM=xterm-256color"].concat(root.argumentsForSession())
            initialWorkingDirectory: root.directory || Quickshell.env("HOME")
            onFinished: {
                if (root.resultPath) {
                    root.resultFile.reload();
                    const status = root.resultFile.text().trim();
                    if (/^(0|[1-9][0-9]{0,2})$/.test(status))
                        root.exitCode = Number(status);
                    root.removeResult.running = true;
                }
                root.finished = true;
            }
        }
    }
}
