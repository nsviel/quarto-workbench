pragma ComponentBehavior: Bound

// The explorer of the bar in a process of its own, for the picker scenario of run.py.
import QtQuick
import Quickshell
import Quickshell.Io
import "./src/core/files"
import "./src/modules/files"

ShellRoot {
    id: shell

    FilesService { id: service }

    FloatingWindow {
        implicitWidth: 700
        implicitHeight: 500

        FileBrowser {
            id: browser
            anchors.fill: parent
            navigation: session.navigation

            FileSession { id: session; service: service }
        }
    }

    function list(item) {
        for (const child of item.children) {
            if (child.hasOwnProperty("contentY") && child.hasOwnProperty("rowHeight"))
                return child;
            const found = list(child);
            if (found)
                return found;
        }
        return null;
    }

    IpcHandler {
        target: "explorer"

        function state(): string {
            const navigation = session.navigation;
            return JSON.stringify({location: session.sources.location,
                names: navigation.visible.map(entry => entry.name), back: navigation.back,
                filter: navigation.filter, selected: navigation.selectedIds(), hidden: navigation.showHidden,
                contentY: shell.list(browser).contentY});
        }
        function go(path: string): void { browser.open(path); }
        function work(filter: string, row: int, scroll: int): void {
            session.navigation.filter = filter;
            session.navigation.select(row, false, false);
            shell.list(browser).contentY = scroll;
        }
    }
}
