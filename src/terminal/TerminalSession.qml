pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import QMLTermWidget 2.0
import "../ui" as Shared

FocusScope {
    id: root

    required property string machine
    required property string title
    property string customTitle: ""
    property string loginProvider: ""
    property string directory: ""
    readonly property alias terminal: display
    property bool finished: false
    property int exitCode: -1
    property string resultPath: ""

    // QMLTermSession reports completion without an exit code. The local
    // wrapper records the status of the actual command.
    readonly property bool reportsExit: !!loginProvider

    property Process prepareResult: Process {
        command: ["/usr/bin/mktemp", "--", (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/quarto-workbench-terminal.XXXXXXXXXX"]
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
            "quarto-workbench-terminal-result", resultPath].concat(command);
    }

    function argumentsForSession() {
        if (loginProvider)
            return wrapped(["python3", "-B", Quickshell.shellPath("src/assistant/providers/provider_login.py"),
                loginProvider, "terminal"]);
        return ["/bin/sh", Quickshell.shellPath("src/terminal/user-shell.sh")];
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
        // Changing the painted item's fill invalidates the whole texture when the view returns.
        // updateImage() alone marks only the terminal cells that changed while it was detached.
        fillColor: root.viewport ? Shared.Config.surfacePanel : "transparent"
        // Kitty's 9 pt at 96 DPI, before scaling by the Qt window's DPR.
        font: Qt.font({
            family: Shared.Config.codeFontFamily,
            pixelSize: Shared.Config.terminalFontSize,
            weight: Font.Normal,
            hintingPreference: Font.PreferFullHinting
        })
        colorScheme: availableColorSchemes.includes("QuartoWorkbench") ? "QuartoWorkbench" : "Tango"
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
