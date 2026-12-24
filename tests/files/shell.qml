pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import QtTest
import "src/core/files"
import "src/core/ui" as Shared
import "src/modules/files"

// Offscreen harness of test_files.py: the real browser over the real local provider, then
// over a synthetic read-only one. TEST_DATA is a throwaway tree built by the test.
ShellRoot {
    id: shell

    readonly property string data: Quickshell.env("TEST_DATA")
    property var steps: []
    property int step: 0
    property int waited: 0
    property int checks: 0

    function check(condition, label) {
        if (!condition)
            throw new Error(label);
        checks++;
    }
    function ok(label) { check(jobs.error === "", label + ": " + jobs.error); }
    function names() { return navigation.visible.map(entry => entry.name); }
    function row(name) { return names().indexOf(name); }
    function pick(...wanted) {
        navigation.clearSelection();
        for (const name of wanted) {
            check(row(name) >= 0, "missing entry " + name);
            navigation.select(row(name), false, true);
        }
    }
    function idle() {
        return !jobs.busy && !provider.loading && jobs.worker !== null;
    }
    // Visible action buttons of a browser, by tooltip or text.
    function actions(item, found) {
        for (const child of item.children) {
            if (!child.visible)
                continue;
            if (child.hasOwnProperty("glyph") && child.hasOwnProperty("tooltip"))
                found.push(child.tooltip || child.text);
            actions(child, found);
        }
        return found;
    }

    TestEvent { id: events }
    // Real pointer and key events, on the row of an entry or below the last one.
    function click(name, modifiers, double) {
        const y = name === "" ? 500 : 0;
        let item = null;
        if (name !== "")
            item = find(browser, child => child.entry && child.entry.name === name);
        const at = item ? item.mapToItem(browser, 200, 13) : Qt.point(500, y);
        check(double ? events.mouseDoubleClickSequence(browser, at.x, at.y, Qt.LeftButton, modifiers, -1)
            : events.mouseClick(browser, at.x, at.y, Qt.LeftButton, modifiers, -1), "click sent");
    }
    function rightClick(name) {
        const item = name === "" ? null : find(browser, child => child.entry && child.entry.name === name);
        const at = item ? item.mapToItem(browser, 200, 13) : Qt.point(500, 500);
        check(events.mouseClick(browser, at.x, at.y, Qt.RightButton, Qt.NoModifier, -1), "right click sent");
    }
    // What the open menu shows, "-" for a separator.
    function listed() {
        const menu = browser.contextMenu;
        return Array.from({ length: menu.count }, (_, index) => menu.itemAt(index))
            .map(item => item.separator ? "-" : item.text).join();
    }
    function choose(text) {
        const menu = browser.contextMenu;
        const item = Array.from({ length: menu.count }, (_, index) => menu.itemAt(index))
            .find(item => item.text === text);
        check(item !== undefined, "no menu entry " + text);
        check(events.mouseClick(item, item.width / 2, item.height / 2, Qt.LeftButton, Qt.NoModifier, -1), "chosen");
    }
    property int changes: 0
    Connections { target: jobs; function onChanged() { shell.changes++; } }
    property int listings: 0     // Listings the local provider handed to the navigation.
    Connections { target: provider; function onEntriesChanged() { shell.listings++; } }
    property int answers: 0
    Connections { target: provider; function onArrived() { shell.answers++; } }
    // Two more browsers over the same service, as a workspace would create them.
    Component { id: browserState; FileSession { service: service } }
    property var left: null
    property var right: null
    // A picker beside the main browser: same service, navigation and preferences of its own.
    Component { id: pickerState; DirectoryPicker { service: service; width: 700; height: 500 } }
    property var picker: null
    property var answered: []
    property var kept: null
    readonly property var pickerBrowser: picker ? find(picker, child => child.hasOwnProperty("navigation")) : null
    function find(item, test) {
        for (const child of item.children) {
            if (test(child))
                return child;
            const found = find(child, test);
            if (found)
                return found;
        }
        return null;
    }

    readonly property Item crumbs: find(browser, child => child.hasOwnProperty("segments"))
    function segment(label) {
        return find(crumbs, child => child.visible && child.hasOwnProperty("glyph") && child.text === label);
    }
    function labels() { return crumbs.shown.map(item => item.label); }
    function pathField() { return find(crumbs, child => child.hasOwnProperty("placeholderText")); }
    function press(item, double) {
        const at = item.mapToItem(browser, item.width / 2, item.height / 2);
        check(double ? events.mouseDoubleClickSequence(browser, at.x, at.y, Qt.LeftButton, Qt.NoModifier, -1)
            : events.mouseClick(browser, at.x, at.y, Qt.LeftButton, Qt.NoModifier, -1), "click sent");
    }
    function doubleClickFreeArea() {
        const at = crumbs.mapToItem(browser, crumbs.width - 8, crumbs.height / 2);
        check(events.mouseDoubleClickSequence(browser, at.x, at.y, Qt.LeftButton, Qt.NoModifier, -1), "double click");
    }
    function type(text) {
        for (const character of text)
            events.keyClickChar(character, Qt.NoModifier, -1);
    }

    // The offscreen platform has no drag and drop: hand the browser the drop it would get.
    function dropOn(source, name, action, target) {
        browser.receive({ hasUrls: true, source: source, proposedAction: action,
            urls: [provider.urlFor(data + "/work/" + name)], accept: () => {} }, target);
    }
    FilesService { id: service }
    FileJobs { id: jobs }
    LocalFileProvider { id: provider; jobs: jobs }
    FileNavigation { id: navigation; provider: provider }

    FileProvider {
        id: memory
        readonly property var tree: ({
            "/": [{ id: "/reports", name: "reports", dir: true, size: 0, modified: null, link: "" },
                  { id: "/readme", name: "readme", dir: false, size: 12, modified: null, link: "" }],
            "/reports": [{ id: "/reports/a", name: "a", dir: false, size: 1, modified: null, link: "" }]
        })
        home: "/"
        places: [{ label: "Root", location: "/" }]
        function go(target) {
            if (!tree[target]) {
                failed(target, "Not found");
                return;
            }
            entries = tree[target];
            location = target;
            arrived(target);
        }
        function parentOf(target) { return "/"; }
        function labelOf(target) { return target; }
    }
    FileNavigation { id: readOnly; provider: memory }

    FloatingWindow {
        implicitWidth: 900
        implicitHeight: 600
        color: "#0b0b0b"

        FileBrowser { id: browser; width: 900; height: 600; navigation: navigation }
        FileBrowser { id: other; width: 900; height: 600; navigation: readOnly; visible: false }
    }

    // [action, condition that ends the wait, assertions]
    Component.onCompleted: {
        steps = [
            [() => {}, () => service.location !== "", () => {
                check(service.location === "/seeded" && service.favorites.join() === "/fav"
                    && service.showHidden && service.sortKey === "size", "preferences restored");
                service.save({ location: "/saved", showHidden: false });
            }],
            [() => navigation.go(data + "/work"), () => names().length > 0, () => {
                check(provider.location === data + "/work", "location");
                check(names().join(",") === "dir,dirlink,sealed,a b#c%20?.txt,broken,file 2,file 10,link",
                    "order, hidden and broken entries: " + names().join(","));
                check(navigation.visible[row("broken")].link === "broken", "broken link");
                check(navigation.visible[row("link")].link === "link", "link");
                check(navigation.visible[row("dirlink")].dir, "directory link");
                navigation.toggleHidden();
                check(names().includes(".hidden"), "hidden shown");
                navigation.toggleHidden();
                navigation.filter = "FILE";
                check(names().join() === "file 2,file 10", "filter");
                navigation.filter = "";
                navigation.sortBy("size");
                check(row("dir") < row("file 10") && row("file 10") > row("file 2"), "size order");
                navigation.sortBy("size");
                check(row("file 10") < row("file 2"), "reverse size order");
                navigation.sortBy("name");

                navigation.select(row("file 2"), false, false);
                navigation.select(row("link"), true, false);
                check(navigation.selection.length === 3, "range selection");
                navigation.select(row("file 10"), false, true);
                check(navigation.selection.length === 2, "toggle selection");
                browser.handleKey(Qt.Key_A, Qt.ControlModifier, "");
                check(navigation.selection.length === 8, "select all");
                browser.handleKey(Qt.Key_Escape, Qt.NoModifier, "");
                check(navigation.selection.length === 0, "escape clears");
                browser.handleKey(Qt.Key_Home, Qt.NoModifier, "");
                browser.handleKey(Qt.Key_Down, Qt.ShiftModifier, "");
                check(navigation.selection.length === 2, "shift+down");
                const offered = actions(browser, []);
                check(offered.includes("New folder"), "new folder button");
                for (const removed of ["Trash", "Rename", "Copy", "Cut", "Paste"])
                    check(!offered.includes(removed), "button: " + removed);
            }],
            // Explicit copy, then paste beside: a duplicate, without question.
            [() => { pick("file 2"); browser.handleKey(Qt.Key_C, Qt.ControlModifier, ""); },
                () => idle(), () => check(jobs.error === "", "copy: " + jobs.error)],
            [() => browser.paste(), () => names().includes("file 2 (copy)"), () => {}],
            // Paste into a folder holding the same name: ask, change nothing.
            [() => navigation.go(data + "/work/dir"), () => provider.location.endsWith("/dir") && !provider.loading,
                () => check(names().join() === "file 2", "target content")],
            [() => browser.paste(), () => jobs.conflicts.length > 0, () => {
                check(jobs.conflicts.join() === "file 2", "conflict name");
                check(names().join() === "file 2", "nothing written before the answer");
            }],
            [() => jobs.resolve("keep"), () => names().includes("file 2 (copy)"), () => {}],
            [() => navigation.goBack(), () => provider.location.endsWith("/work") && names().includes("dirlink"), () => {
                check(navigation.forward.length === 1, "forward history");
            }],
            [() => navigation.goForward(), () => provider.location.endsWith("/dir") && !provider.loading, () => {}],
            [() => navigation.up(), () => provider.location.endsWith("/work") && names().includes("dirlink"), () => {}],
            [() => browser.askName("folder"), () => browser.prompt === "folder", () => {}],
            [() => provider.createFolder("new"), () => names().includes("new"), () => browser.cancelPrompt()],
            [() => provider.createFolder("new"), () => jobs.error !== "", () => jobs.dismiss()],
            // Renaming onto an existing name must fail.
            [() => provider.rename(data + "/work/file 10", "file 2"), () => jobs.error !== "",
                () => jobs.dismiss()],
            [() => provider.rename(data + "/work/file 10", "renamed"), () => names().includes("renamed"), () => {}],
            // Cut and paste moves, and empties the clipboard.
            [() => { pick("renamed"); browser.copySelection(true); }, () => idle(), () => {}],
            [() => navigation.go(data + "/work/new"), () => provider.location.endsWith("/new") && !provider.loading, () => {}],
            [() => browser.paste(), () => names().includes("renamed"), () => {}],
            [() => navigation.up(), () => names().includes("dirlink"), () => check(!names().includes("renamed"), "moved")],
            // Drop URLs on a folder: copy.
            [() => provider.drop([provider.urlFor(data + "/work/a b#c%20?.txt")], data + "/work/new", false),
                () => idle(), () => check(jobs.error === "", "drop: " + jobs.error)],
            [() => { pick("broken", "link"); browser.trashSelection(); },
                () => !names().includes("link") && !names().includes("broken"), () => {}],
            [() => navigation.go(data + "/denied"), () => navigation.error !== "", () => {
                check(provider.location === data + "/work", "a refused folder keeps the location");
            }],
            [() => navigation.go(data + "/work/sealed"), () => provider.location.endsWith("/sealed") && !provider.loading, () => {
                check(!provider.canPaste && !provider.canTrash && !provider.canCreateFolder, "read-only folder");
                check(!actions(browser, []).includes("New folder"), "no new folder in a read-only folder");
            }],
            [() => navigation.go(data + "/gone/deeper"), () => navigation.error.startsWith("deeper"), () => {
                check(provider.location === data + "/work/sealed", "a missing folder keeps the location");
            }],
            // The folder being shown disappears: climb to the parent.
            [() => navigation.go(data + "/work"), () => names().includes("dirlink"), () => {}],
            [() => provider.createFolder("doomed"), () => names().includes("doomed"), () => {}],
            [() => navigation.go(data + "/work/doomed"), () => provider.location.endsWith("/doomed") && !provider.loading, () => {}],
            [() => provider.trash([provider.location]),
                () => provider.location === data + "/work" && names().includes("dirlink"), () => {}],
            // Second provider: read-only, same browser.
            [() => { browser.visible = false; other.visible = true; readOnly.go("/"); }, () => true, () => {
                check(readOnly.visible.map(entry => entry.name).join() === "reports,readme", "synthetic listing");
                const shown = actions(other, []);
                for (const absent of ["Trash", "Rename", "Copy", "Cut", "Paste", "New folder"])
                    check(!shown.includes(absent), "offered on a read-only provider: " + absent);
                other.handleKey(Qt.Key_A, Qt.ControlModifier, "");
                for (const key of [Qt.Key_C, Qt.Key_X, Qt.Key_V])
                    other.handleKey(key, Qt.ControlModifier, "");
                other.handleKey(Qt.Key_Delete, Qt.NoModifier, "");
                other.handleKey(Qt.Key_F2, Qt.NoModifier, "");
                check(other.prompt === "", "no rename prompt");
                readOnly.activate(1);
                readOnly.activate(0);
                check(memory.location === "/reports" && readOnly.back.join() === "/", "synthetic navigation");
                other.handleKey(Qt.Key_Left, Qt.AltModifier, "");
                check(memory.location === "/", "synthetic back");

                // The status under the places: whole, partial or absent size.
                const status = find(other, child => child.objectName === "status");
                const shows = (count, size) => check(status.count === count && status.size === size,
                    "status: " + status.count + " / " + status.size);
                const entry = (name, size, dir, link) =>
                    ({ id: "/" + name, name: name, dir: !!dir, size: size, modified: null, link: link || "" });
                readOnly.clearSelection();
                shows("2 items", "≥ 12 B");
                memory.entries = [entry("a", 1500), entry("b", 500), entry(".c", 7)];
                shows("2 items", "2.0 KB");
                readOnly.filter = "a";
                shows("2 items", "2.0 KB");
                readOnly.select(0, false, false);
                shows("1 selected", "1.5 KB");
                readOnly.filter = "";
                readOnly.clearSelection();
                readOnly.toggleHidden();
                shows("3 items", "2.0 KB");
                readOnly.toggleHidden();
                memory.entries = [entry("folder", 4096, true), entry("unknown", -1), entry("gone", 0, false, "broken")];
                shows("3 items", "");
                memory.entries = [entry("empty", 0)];
                shows("1 item", "0 B");
                memory.entries = [];
                shows("0 items", "");
                browser.visible = true;
                other.visible = false;
            }],
            [() => { check(navigation.places.some(place => place.location === "/"), "root place");
                check(navigation.places.find(place => place.label === "Documents").location
                    === Quickshell.env("HOME") + "/Desktop/Documents", "documents under the desktop"); navigation.go("/"); },
                () => provider.location === "/" && names().includes("usr"), () => {
                    check(navigation.visible[row("usr")].id === "/usr", "entries under root");
                }],
            [() => navigation.go(data + "/work"), () => names().includes("dirlink"), () => {}],
            [() => {}, () => find(browser, child => child.entry && child.entry.name === "sealed") !== null, () => {
                click("file 2", Qt.NoModifier);
                check(navigation.selectedIds().join() === data + "/work/file 2", "click selects");
                click("new", Qt.ControlModifier);
                check(navigation.selection.length === 2, "ctrl+click adds");
                click("sealed", Qt.ShiftModifier);
                check(navigation.selection.length >= 2, "shift+click ranges");
                click("", Qt.NoModifier);
                check(navigation.selection.length === 0, "click below the rows clears");
                click("file 2", Qt.NoModifier);
                events.keyClick(Qt.Key_Down, Qt.NoModifier, -1);
                check(navigation.selection[0]?.name === "file 2 (copy)", "key reaches the list");
                events.keyClickChar("n", Qt.NoModifier, -1);
                events.keyClickChar("e", Qt.NoModifier, -1);
                events.keyClickChar("w", Qt.NoModifier, -1);
                check(navigation.filter === "new" && names().join() === "new", "typing filters: " + navigation.filter);
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                check(navigation.filter === "", "escape leaves the filter");

                // The magnifier opens the filter field and closes it again.
                const field = () => find(browser, child => child.placeholderText === "Filter");
                const loupe = () => find(browser, child => child.tooltip === "Filter");
                check(!field().visible, "filter closed by default");
                press(loupe(), false);
                check(field().visible && field().activeFocus, "the magnifier opens the filter");
                type("new");
                check(names().join() === "new", "filtered: " + names().join());
                press(loupe(), false);
                check(!field().visible && navigation.filter === "" && names().includes("dir"),
                    "a second click closes and clears it");
                events.keyClick(Qt.Key_F, Qt.ControlModifier, -1);
                check(field().visible && field().activeFocus, "ctrl+f opens it");
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                check(!field().visible, "escape closes it");
                events.keyClick(Qt.Key_L, Qt.ControlModifier, -1);
                for (const character of "new")
                    events.keyClickChar(character, Qt.NoModifier, -1);
                events.keyClick(Qt.Key_Return, Qt.NoModifier, -1);
            }],
            [() => {}, () => provider.location === data + "/work/new" && !provider.loading, () => {
                events.keyClick(Qt.Key_Backspace, Qt.NoModifier, -1);
            }],
            [() => {}, () => provider.location === data + "/work" && !provider.loading
                && find(browser, child => child.entry && child.entry.name === "dir") !== null,
                () => click("dir", Qt.NoModifier, true)],
            [() => {}, () => provider.location === data + "/work/dir", () => {}],
            [() => navigation.go(data + "/work"), () => names().includes("dirlink"), () => {}],
            // Breadcrumb: segments of the logical path, typing on demand.
            [() => navigation.go(data + "/work/new"), () => provider.location.endsWith("/new") && !provider.loading, () => {
                check(crumbs.height === Shared.Config.controlHeight, "bar height");
                check(crumbs.segments[0].location === "/" && crumbs.segments.map(item => item.location).pop()
                    === data + "/work/new", "segments from the root");
                check(crumbs.segments.slice(1).map(item => item.label).join("/") === (data + "/work/new").slice(1), "labels");
                check(!crumbs.editing && !pathField().visible, "not editing");
            }],
            [() => press(segment("work"), false), () => provider.location === data + "/work" && !provider.loading, () => {
                check(navigation.back.slice(-1)[0] === data + "/work/new", "a segment goes through the history");
                check(!crumbs.editing, "a click does not edit");
            }],
            [() => doubleClickFreeArea(), () => crumbs.editing, () => {
                check(pathField().activeFocus && pathField().selectedText === data + "/work", "full path selected");
                type("zzz");
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                check(!crumbs.editing && provider.location === data + "/work", "escape cancels");
                events.keyClick(Qt.Key_L, Qt.ControlModifier, -1);
                check(crumbs.editing && pathField().text === data + "/work", "the cancelled text is gone");
                type("missing-folder");
                events.keyClick(Qt.Key_Return, Qt.NoModifier, -1);
            }],
            [() => {}, () => navigation.error !== "" && crumbs.editing, () => {
                check(navigation.error.startsWith("missing-folder"), "error: " + navigation.error);
                check(pathField().text === "missing-folder" && pathField().activeFocus, "typed text comes back");
                check(provider.location === data + "/work", "location kept");
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                navigation.error = "";
                // Ctrl+L from the filter.
                events.keyClick(Qt.Key_F, Qt.ControlModifier, -1);
                events.keyClick(Qt.Key_L, Qt.ControlModifier, -1);
                check(crumbs.editing && pathField().activeFocus, "ctrl+l from the filter");
                events.keyClick(Qt.Key_F, Qt.ControlModifier, -1);
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                // Keyboard activation of a focused segment.
                segment("/").forceActiveFocus(Qt.TabFocusReason);
                events.keyClick(Qt.Key_Return, Qt.NoModifier, -1);
            }],
            [() => {}, () => provider.location === "/" && !provider.loading, () => {
                check(crumbs.segments.length === 1 && labels().join() === "/", "root alone");
            }],
            [() => browser.open(data + "/work/dir"),
                () => provider.location === data + "/work/dir" && !provider.loading && segment("dir") !== null, () => {}],
            // Double-clicking a segment edits; on a parent, the path of the folder reached.
            [() => press(segment("dir"), true), () => crumbs.editing, () => {
                check(pathField().text === data + "/work/dir", "current segment edits");
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                press(segment("work"), true);
                check(crumbs.editing, "parent segment edits");
            }],
            [() => {}, () => provider.location === data + "/work" && !provider.loading, () => {
                check(crumbs.editing && pathField().activeFocus && pathField().selectedText === data + "/work",
                    "the field follows: " + pathField().text);
                events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1);
                browser.open(data + "/work/dir");
            }],
            // A long path folds its middle and keeps the current folder and a free area.
            [() => {}, () => provider.location === data + "/work/dir" && !provider.loading, () => {
                browser.width = 560;
                crumbs.segments = Array.from({ length: 12 }, (_, index) =>
                    ({ label: index ? "a rather long folder " + index : "/", location: "/x" + index }));
                check(labels()[0] === "/" && labels()[1] === "…" && labels().slice(-1)[0] === "a rather long folder 11",
                    "folded: " + labels().join("|"));
                check(crumbs.shown[1].location === "/x" + (crumbs.tail - 1), "ellipsis leads to the closest hidden");
                crumbs.segments = [{ label: "/", location: "/" }, { label: "n".repeat(200), location: "/n" }];
            }],
            [() => {}, () => segment("n".repeat(200)) !== null, () => {
                const long = segment("n".repeat(200));
                const end = long.mapToItem(crumbs, long.width, 0).x;
                check(long.width > 0 && end <= crumbs.width - crumbs.freeWidth, "elided before the free area: " + end);
                browser.width = 900;
                crumbs.segments = Qt.binding(() => provider.trail(provider.location));
            }],
            [() => navigation.go(data + "/work"), () => names().includes("dirlink"), () => {}],
            // Inside the browser a drag moves; Ctrl or another application copies.
            [() => dropOn(browser.dragSource, "file 2 (copy)", Qt.MoveAction, data + "/work/new"),
                () => !names().includes("file 2 (copy)") && idle(), () => check(jobs.error === "", "drag move: " + jobs.error)],
            [() => dropOn(null, "file 2", Qt.MoveAction, data + "/work/new"), () => idle(), () => {}],
            [() => dropOn(browser.dragSource, "a b#c%20?.txt", Qt.CopyAction, data + "/work/dir"), () => idle(), () => {}],
            [() => dropOn(browser.dragSource, "file 2", Qt.MoveAction, data + "/work/dir"),
                () => jobs.conflicts.length > 0, () => jobs.cancel()],

            // Contextual menus.
            [() => rightClick(""), () => browser.contextMenu.opened, () => {
                check(listed() === "New folder,New file,-,Paste,Copy path,-,Open in terminal,Open in Zed,Refresh", "blank menu: " + listed());
                check(browser.selection.length === 0, "blank clears the selection");
                shell.changes = 0;
                choose("Open in terminal");
            }],
            [() => {}, () => shell.changes === 1 && !browser.contextMenu.visible, () => ok("terminal here")],
            [() => rightClick("dir"), () => browser.contextMenu.opened, () => {
                check(listed() === "Open,Open in terminal,Open in Zed,-,Copy,Cut,Rename,Copy path,-,Trash", "folder menu: " + listed());
                check(browser.selection.map(entry => entry.name).join() === "dir", "right click selects");
                shell.changes = 0;
                choose("Open in terminal");
            }],
            [() => {}, () => shell.changes === 1 && !browser.contextMenu.visible, () => ok("terminal in folder")],
            [() => rightClick("new"), () => browser.contextMenu.opened, () => choose("Rename")],
            [() => {}, () => browser.prompt === "rename", () => browser.cancelPrompt()],
            [() => rightClick("a b#c%20?.txt"), () => browser.contextMenu.opened, () => {
                check(listed() === "Open,Open in Zed,-,Copy,Cut,Rename,Copy path,-,Trash", "file menu: " + listed());
                shell.changes = 0;
                choose("Open in Zed");
            }],
            [() => {}, () => shell.changes === 1 && !browser.contextMenu.visible, () => {
                ok("file in Zed");
                navigation.select(row("dir"), false, true);
            }],
            [() => rightClick("dir"), () => browser.contextMenu.opened, () => {
                check(listed() === "Open in Zed,-,Copy,Cut,Copy path,-,Trash", "several entries: " + listed());
                shell.changes = 0;
                choose("Copy path");
            }],
            [() => {}, () => shell.changes === 1 && !browser.contextMenu.visible, () => ok("paths copied")],
            // The name is typed in the list, extension included.
            [() => rightClick(""), () => browser.contextMenu.opened, () => choose("New file")],
            [() => {}, () => browser.prompt === "file" && !browser.contextMenu.visible, () => {
                shell.changes = 0;
                type("notes.md");
                events.keyClick(Qt.Key_Return, Qt.NoModifier, -1);
            }],
            [() => {}, () => shell.changes === 1 && names().includes("notes.md"), () => {
                ok("new file");
                check(browser.prompt === "", "field gone");
            }],
            [() => { browser.askName("file"); type("file 2"); shell.changes = 0; events.keyClick(Qt.Key_Return, Qt.NoModifier, -1); },
                () => shell.changes === 1, () => {
                check(jobs.error.includes("exists"), "existing name refused: " + jobs.error);
                jobs.dismiss();
            }],
            [() => { browser.askName("file"); type("never"); events.keyClick(Qt.Key_Escape, Qt.NoModifier, -1); },
                () => browser.prompt === "", () => check(!names().includes("never"), "cancelled")],
            [() => { browser.askName("file"); navigation.go(data + "/work/dir"); },
                () => provider.location === data + "/work/dir", () => check(browser.prompt === "", "left the folder")],
            [() => { browser.visible = false; other.visible = true; readOnly.go("/"); }, () => true, () => {
                const texts = () => other.menuActions(false).map(item => item.separator ? "-" : item.text).join();
                check(texts() === "Refresh", "read-only blank menu: " + texts());

                // Where the declared actions show, on a provider that has every program.
                const all = { tools: { terminal: true, editor: true, clipboard: true }, location: "/w",
                    diskPath: id => id, pathText: id => id };
                const offered = (...entries) => browser.contextActions.offered(all,
                    entries.map(([name, dir, link]) => ({ id: "/w/" + name, name: name, dir: dir, link: link || "" })))
                    .map(action => action.text).join();
                check(offered() === "Open in terminal,Open in Zed,Copy path", "blank: " + offered());
                for (const name of ["photo.png", "a.pdf", "a.tar.gz", "a.docx", "data.parquet"])
                    check(offered([name, false]) === "Copy path", name + ": " + offered([name, false]));
                for (const name of ["main.py", "notes.md", "Makefile", "LICENCE", "unknown.xyz", "table.csv"])
                    check(offered([name, false]) === "Open in Zed,Copy path", name + ": " + offered([name, false]));
                check(offered(["a", true], ["b", true]) === "Open in Zed,Copy path", "two folders");
                check(offered(["a.txt", false], ["b.png", false]) === "Copy path", "a mix with an image");
                check(offered(["gone", false, "broken"]) === "Copy path", "broken link");
                browser.visible = true;
                other.visible = false;
                readOnly.clearSelection();
            }],
            [() => navigation.go(data + "/work"), () => provider.location === data + "/work" && !provider.loading
                && names().includes("notes.md"), () => {}],
            // A refresh that finds nothing new hands over no new listing.
            [() => { shell.listings = 0; shell.answers = 0; provider.refresh(); }, () => shell.answers === 1 && !provider.loading,
                () => check(shell.listings === 0, "unchanged folder listed again: " + shell.listings)],
            // Files arriving one by one are all shown, in fewer listings than files.
            [() => { shell.listings = 0; Quickshell.execDetached(["sh", "-c",
                    "i=0; while [ $i -lt 30 ]; do : > \"$1/burst-$i\"; i=$((i+1)); sleep 0.02; done", "sh", data + "/work"]); },
                () => names().filter(name => name.startsWith("burst-")).length === 30,
                () => check(shell.listings > 0 && shell.listings < 15, "coalesced: " + shell.listings)],
            [() => Quickshell.execDetached(["sh", "-c", "rm \"$1\"/burst-*", "sh", data + "/work"]),
                () => !names().some(name => name.startsWith("burst-")), () => {}],
            // Sorting backwards is the exact reverse, folders staying first.
            [() => {}, () => true, () => {
                const forward = navigation.visible.map(entry => entry.name);
                const folders = navigation.visible.filter(entry => entry.dir).length;
                navigation.sortBy("name");
                check(names().join() === forward.slice(0, folders).reverse()
                    .concat(forward.slice(folders).reverse()).join(), "reverse: " + names().join());
                navigation.sortBy("name");
                check(names().join() === forward.join(), "back");
            }],
            // Each browser has its own folder, selection and history; preferences and
            // operations are shared.
            [() => { shell.left = browserState.createObject(shell); shell.right = browserState.createObject(shell); },
                () => left.navigation.provider.location !== "" && right.navigation.provider.location !== "",
                () => check(service.panels === 2, "panels: " + service.panels)],
            [() => { left.navigation.go(data + "/work"); right.navigation.go(data + "/work/dir"); },
                () => left.sources.location === data + "/work" && right.sources.location === data + "/work/dir"
                    && left.navigation.visible.length > 0 && right.navigation.visible.length > 0, () => {
                left.navigation.select(0, false, false);
                check(right.navigation.selection.length === 0, "selections are separate");
                const hidden = right.navigation.showHidden;
                left.navigation.toggleHidden();
                check(right.navigation.showHidden === !hidden && service.showHidden === !hidden, "shared preference");
                left.navigation.toggleHidden();
                const before = service.favorites.length;
                left.navigation.toggleFavorite();
                right.navigation.toggleFavorite();
                check(service.favorites.length === before + 2 && left.navigation.places.length
                    === right.navigation.places.length, "favorites from both browsers");
                left.navigation.toggleFavorite();
                right.navigation.toggleFavorite();
            }],
            [() => right.navigation.go(data + "/work"), () => right.sources.location === data + "/work", () => {}],
            [() => left.sources.createFolder("seen-by-both"), () => [left, right].every(session =>
                session.navigation.visible.some(entry => entry.name === "seen-by-both")), () => ok("shared operation")],
            [() => { left.destroy(); right.destroy(); }, () => service.panels === 0,
                () => service.save({ location: "/saved" })],
            [() => navigation.go(data + "/work"), () => provider.location === data + "/work" && !provider.loading
                    && names().includes("dir"), () => {
                pick("dir");
                navigation.filter = "d";
                kept = { location: service.location, back: navigation.back.join(), hidden: service.showHidden,
                    favorites: service.favorites.join(), selection: navigation.selectedIds().join() };
                shell.picker = pickerState.createObject(browser.parent, { start: data + "/work/dir" });
                picker.accepted.connect(directory => shell.answered = answered.concat([directory]));
                picker.canceled.connect(() => shell.answered = answered.concat(["canceled"]));
            }],
            [() => {}, () => picker.directory === data + "/work/dir", () => {
                const own = pickerBrowser.navigation;
                check(service.panels === 1, "panels: " + service.panels);
                check(own !== navigation && own.back.length === 0 && own.filter === ""
                    && own.selection.length === 0, "a fresh navigation");
                check(!pickerBrowser.editableFavorites, "favorites are not editable in a picker");
                own.go(data + "/work");
            }],
            [() => {}, () => picker.directory === data + "/work" && pickerBrowser.navigation.visible.length > 1, () => {
                const own = pickerBrowser.navigation;
                own.select(0, false, false);
                own.filter = "file";
                own.toggleHidden();
                check(own.back.join() === data + "/work/dir", "its own history");
                check(service.showHidden === kept.hidden && navigation.showHidden === kept.hidden,
                    "a picker changes no stored preference");
                check(navigation.filter === "d" && navigation.back.join() === kept.back
                    && navigation.selectedIds().join() === kept.selection, "the main browser is untouched");
                check(service.location === kept.location && service.favorites.join() === kept.favorites,
                    "nothing remembered");
                pickerBrowser.open(data + "/work/dir");
            }],
            [() => {}, () => picker.directory === data + "/work/dir", () => {
                const button = text => find(picker, child => child.visible && child.text === text
                    && child.hasOwnProperty("primary"));
                check(button("Open").enabled, "Open offered");
                button("Open").clicked();
                pickerBrowser.leave();
                check(answered.join() === data + "/work/dir,canceled", "answers: " + answered.join());
                picker.destroy();
                shell.picker = null;
            }],
            [() => {}, () => service.panels === 0, () => {
                check(navigation.filter === "d" && navigation.selectedIds().join() === kept.selection
                    && provider.location === data + "/work", "the main browser outlives the picker");
                navigation.filter = "";
                navigation.clearSelection();
            }]
        ];
        runner.start();
    }

    Timer {
        id: pictureTimer
        interval: 400
        onTriggered: browser.grabToImage(image => {
            image.saveToFile(Quickshell.env("TEST_SCREENSHOT"));
            Qt.quit();
        })
    }

    property bool started: false
    Timer {
        id: runner
        interval: 30
        repeat: true
        onTriggered: {
            try {
                const [action, done, assertions] = shell.steps[shell.step];
                if (!shell.started) {
                    shell.started = true;
                    shell.waited = 0;
                    action();
                    return;
                }
                if (!done()) {
                    if (++shell.waited > 200)
                        throw new Error("timeout; error=" + jobs.error + " " + navigation.error
                            + " entries=" + shell.names().join(","));
                    return;
                }
                assertions();
                shell.started = false;
                if (++shell.step < shell.steps.length)
                    return;
                stop();
                console.log("FILES PASS", shell.checks);
                const picture = Quickshell.env("TEST_SCREENSHOT");
                if (!picture) {
                    Qt.quit();
                    return;
                }
                shell.pick("file 2", "new");
                pictureTimer.start();
            } catch (error) {
                stop();
                console.log("FILES FAIL step " + shell.step + ": " + error.message);
                Qt.quit();
            }
        }
    }
}
