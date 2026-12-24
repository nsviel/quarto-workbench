pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property var hosts: Object.freeze(["fixe", "server", "laptop"])
    readonly property string remoteEditor: Quickshell.shellPath("src/core/terminal/remote_editor.py")
    property var remoteChoices: ({hosts: [], zed: false, folders: {}})
    readonly property bool loadingRemoteChoices: remoteProbe.running
    readonly property bool openingZed: zedLaunch.running
    signal zedFinished(string error)

    property Process remoteProbe: Process {
        command: ["python3", "-B", root.remoteEditor, "list"]
        stdout: StdioCollector { id: choices }
        onExited: code => {
            const result = code === 0 ? JSON.parse(choices.text) : {hosts: [], zed: false, folders: {}};
            result.hosts = root.hosts.filter(host => result.hosts.includes(host));
            root.remoteChoices = result;
        }
    }

    property Process zedLaunch: Process {
        stderr: StdioCollector { id: launchError }
        onExited: code => {
            if (code === 0)
                root.refreshRemoteChoices();
            root.zedFinished(code === 0 ? "" : launchError.text.trim() || "Zed could not be opened.");
        }
    }

    function refreshRemoteChoices() {
        remoteProbe.running = true;
    }

    function openZed(host, folder) {
        if (zedLaunch.running || !remoteChoices.zed || !remoteChoices.hosts.includes(host))
            return false;
        zedLaunch.command = ["python3", "-B", remoteEditor, "open", host, folder];
        zedLaunch.running = true;
        return true;
    }

    // Folder in which new local sessions start; the home folder when empty.
    property string localDirectory: ""
    property list<TerminalSession> sessions
    property TerminalSession selected: null
    readonly property TerminalSession herdrSession: sessions.find(session => session.herdr) ?? null
    property var herdrShellPids: new Set()

    function refreshHerdrClients() {
        herdrClients.running = true;
    }

    function hostsHerdr(session) {
        return !session.finished && !session.host
            && (session.herdr || herdrShellPids.has(session.terminal.session.getShellPID()));
    }

    function findHerdrShells(output) {
        const shells = new Set(sessions.filter(session => !session.host && !session.finished)
            .map(session => session.terminal.session.getShellPID()).filter(pid => pid > 0));
        const parents = new Map();
        const clients = [];
        for (const line of output.trim().split("\n")) {
            const [pid, parent, tty, command] = line.trim().split(/\s+/);
            parents.set(Number(pid), Number(parent));
            if (command === "herdr" && tty?.startsWith("pts/"))
                clients.push(Number(pid));
        }
        const matches = new Set();
        for (const client of clients) {
            for (let pid = client; pid > 1; pid = parents.get(pid)) {
                if (shells.has(pid)) {
                    matches.add(pid);
                    break;
                }
            }
        }
        return matches;
    }

    property Process herdrClients: Process {
        command: ["/usr/bin/ps", "-eo", "pid=,ppid=,tty=,comm="]
        stdout: StdioCollector { id: clientProcesses }
        onExited: code => root.herdrShellPids = code === 0 ? root.findHerdrShells(clientProcesses.text) : new Set()
    }

    property TerminalSession mounted: null
    property var owner: null
    property Item viewport: null
    // A local Update is followed through the state files that dotfiles-update writes (a systemd path unit).
    // Only an Update running on a peer needs a periodic, targeted reading of that peer's maintenance.
    readonly property var remoteMaintenanceHosts: [...new Set(sessions
        .filter(session => session.maintenance && !session.finished && session.host)
        .map(session => session.host))]

    property Process refreshAudits: Process {
        command: ["/usr/bin/systemctl", "--user", "--no-block", "start", "security-audits.service"]
    }

    function refreshMaintenance(host) {
        if (host && !hosts.includes(host))
            return;
        Quickshell.execDetached(["/usr/bin/systemctl", "--user", "--no-block", "start",
            "security-audits-maintenance@" + (host || "local") + ".service"]);
    }

    property Timer maintenanceTimer: Timer {
        interval: 10000
        repeat: true
        running: root.remoteMaintenanceHosts.length > 0
        onTriggered: root.remoteMaintenanceHosts.forEach(host => root.refreshMaintenance(host))
    }

    property FileView hostnameFile: FileView {
        path: "/proc/sys/kernel/hostname"
        blockLoading: true
    }

    function open(panel, mount, host, destination, maintenance = false, loginProvider = "", herdrProgram = []) {
        if (owner && owner !== panel) {
            const previous = owner;
            release(previous);
            previous.open = false;
        }
        owner = panel;
        viewport = mount;
        if (herdrProgram.length > 0)
            openHerdr(herdrProgram);
        else if (loginProvider)
            openProviderLogin(loginProvider);
        else if (maintenance)
            openMaintenance(host, destination);
        else if (host)
            openSsh(host, destination);
        else if (sessions.length === 0)
            create("");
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

    function validTarget(host, destination) {
        return hosts.includes(host) && typeof destination === "string"
            && /^[a-zA-Z0-9_][a-zA-Z0-9_.@:-]*$/.test(destination);
    }

    function tabTitle(session) {
        if (session.herdr)
            return "Herdr";
        if (session.loginProvider)
            return ({claude: "Claude sign-in", codex: "Codex sign-in", protonPass: "Proton Pass sign-in",
                protonVpn: "Proton VPN sign-in", protonDrive: "Proton Drive sign-in"})[session.loginProvider];

        let number = 0;
        for (const entry of sessions) {
            if (entry.machine === session.machine && !entry.loginProvider && !entry.herdr)
                number++;
            if (entry === session)
                break;
        }
        return session.machine + (session.maintenance ? " Update " : " ") + number;
    }

    function create(host, destination = host, maintenance = false, loginProvider = "") {
        if (!viewport || (host && !validTarget(host, destination)))
            return false;
        const machine = host || hostnameFile.text().trim() || "localhost";
        const session = sessionComponent.createObject(sessionStorage, {
            host, destination, machine, maintenance, loginProvider,
            directory: host ? "" : localDirectory
        }) as TerminalSession;
        if (!session)
            return false;
        sessions = [...sessions, session];
        select(session);
        session.start();
        if (maintenance)
            refreshMaintenance(host);
        return true;
    }

    function createOnSelectedMachine() {
        return create(selected?.host ?? "", selected?.destination ?? "");
    }

    function openSsh(host, destination) {
        if (!validTarget(host, destination))
            return false;
        const session = sessions.find(entry => entry.host === host
            && entry.destination === destination && !entry.maintenance && !entry.herdr && !entry.finished);
        if (session) {
            select(session);
            return true;
        }
        return create(host, destination);
    }

    function openMaintenance(host, destination) {
        if (host && !validTarget(host, destination))
            return false;
        const session = sessions.find(entry => entry.maintenance && entry.host === host && !entry.finished);
        if (session) {
            select(session);
            return true;
        }
        return create(host, destination, true);
    }

    function openProviderLogin(provider) {
        if (!["claude", "codex", "protonPass", "protonVpn", "protonDrive"].includes(provider))
            return false;
        return create("", "", false, provider);
    }

    function openHerdr(program) {
        if (!viewport || program.length === 0)
            return false;
        const previous = herdrSession;
        if (previous && !previous.finished) {
            select(previous);
            return true;
        }

        const session = sessionComponent.createObject(sessionStorage, {
            host: "", destination: "", machine: hostnameFile.text().trim() || "localhost",
            program, herdr: true, forwardMouseMotion: true
        }) as TerminalSession;
        if (!session)
            return false;

        sessions = previous ? sessions.map(entry => entry === previous ? session : entry) : [...sessions, session];
        select(session);
        previous?.destroy();
        session.start();
        return true;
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
            onFinishedChanged: {
                if (maintenance && finished) {
                    // Installed packages and the update count changed: one full collection, plus the targeted one.
                    root.refreshAudits.running = true;
                    root.refreshMaintenance(host);
                }
            }
        }
    }
}
