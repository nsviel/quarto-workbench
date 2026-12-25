pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    // Folder in which new local sessions start; the home folder when empty.
    property string localDirectory: ""
    property list<TerminalSession> sessions
    property TerminalSession selected: null

    property TerminalSession mounted: null
    property var owner: null
    property Item viewport: null
    property FileView hostnameFile: FileView {
        path: "/proc/sys/kernel/hostname"
        blockLoading: true
    }

    function open(panel, mount) {
        if (owner && owner !== panel) {
            const previous = owner;
            release(previous);
            previous.open = false;
        }
        owner = panel;
        viewport = mount;
        if (sessions.length === 0)
            create();
        else
            showSelected();
    }

    function release(panel) {
        if (owner !== panel)
            return;
        hideSelected();
        viewport = null;
        owner = null;
    }

    function tabTitle(session) {
        if (session.loginProvider)
            return session.loginProvider === "claude" ? "Claude sign-in" : "Codex sign-in";

        let number = 0;
        for (const entry of sessions) {
            if (!entry.loginProvider)
                number++;
            if (entry === session)
                break;
        }
        return session.machine + " " + number;
    }

    function create(loginProvider = "") {
        if (!viewport)
            return false;
        const session = sessionComponent.createObject(sessionStorage, {
            machine: hostnameFile.text().trim() || "localhost",
            loginProvider,
            directory: localDirectory
        }) as TerminalSession;
        if (!session)
            return false;
        sessions = [...sessions, session];
        select(session);
        session.start();
        return true;
    }

    function openProviderLogin(provider) {
        if (provider !== "claude" && provider !== "codex")
            return false;
        return create(provider);
    }

    function hideSelected() {
        if (!mounted)
            return;
        mounted.inputEnabled = false;
        mounted.viewport = null;
        mounted = null;
    }

    function showSelected() {
        const session = selected;
        if (mounted !== session)
            hideSelected();
        if (!session || !viewport)
            return;
        mounted = session;
        session.viewport = viewport;
        session.inputEnabled = true;
        Qt.callLater(session.focusTerminal);
    }

    function select(session) {
        selected = session;
        showSelected();
    }

    function close(session) {
        const index = sessions.indexOf(session);
        if (index < 0)
            return;
        const wasSelected = selected === session;
        if (wasSelected)
            select(null);
        sessions = sessions.filter(entry => entry !== session);
        if (session.loginProvider && !session.finished)
            session.finished = true;
        session.destroy();
        if (wasSelected)
            select(sessions[Math.min(index, sessions.length - 1)] ?? null);
        if (sessions.length === 0 && owner)
            owner.open = false;
    }

    property Item sessionStorage: Item { visible: false }

    property Component sessionComponent: Component {
        TerminalSession {
            id: terminalSession
            title: customTitle || root.tabTitle(terminalSession)
        }
    }
}
