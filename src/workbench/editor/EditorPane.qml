pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../../ui" as Shared
import "Pads.js" as Pads
import "Snippets.js" as Snippets
import "../../ui/controls/ColorNotation.js" as Notation

// Source of the current selection. The buffer replaces exactly the lines it was loaded from.
Item {
    id: root

    required property var backend
    required property var app
    property string doc: ""
    property int startLine: 0
    property bool open: true            // folded, only its header is left
    readonly property real headerHeight: toolbar.height
    onOpenChanged: if (!open) search.visible = false
    property string base: ""
    property string baseRevision: ""
    property bool loading: false
    property bool inFlight: false
    property bool saveFailed: false     // the last write failed: tried again at the next change
    property var sent: null             // the text on its way to the file
    property var unanswered: null       // the same, when the backend stopped before answering
    property var afterSave: []
    property var lastSave: null
    property var conflict: null
    // {recovery} while the file of the document is gone and the buffer is not in it: nothing is
    // saved, the recovery copy follows the typing.
    property var gone: null
    property int token: 0
    property int syntaxToken: 0
    property string syntaxSent: ""
    property var beforeSnippet: null    // the buffer a snippet replaced, until it is saved
    property var pendingCaret: null
    // Expand and Shrink Selection: ranges are {from, to} as [line of the file, column].
    property var selectionStack: []
    // A structure selected as such: its lines are painted, no text is selected and the cursor stays.
    property bool structural: false
    property bool acting: false         // the text is selected for the time of one operation
    property bool caretPlaced: false    // moved since the lines were shown, by the user
    property bool placing: false
    property var structureBox: null     // {top, bottom, kind} of the lines painted
    // Blank lines kept after each slide to write in (Pads.js): shown, not written until used.
    property var gaps: []
    property string shownText: ""       // the buffer the gaps were placed in
    property bool padding: false
    readonly property var virtualLines: Pads.virtual(field.text, gaps)
    property var selectionHere: null    // the range they last selected
    property string selectionText: ""   // the buffer it was selected in
    property string selectionNode: ""   // the slide, section or block it is, if any
    property var pendingRange: null     // to select once a wider view is loaded
    property int expandToken: 0
    property string expandSent: ""
    property var tokenLines: []
    property int errorLine: -1          // of the buffer, where Q2 gave up on an error
    property string tokenKey: ""
    property var structures: []         // of the lines shown, drawn in the margin
    property int structureToken: 0
    readonly property alias margin: structureMargin
    readonly property alias folding: folds
    // What the header button folds or opens together.
    readonly property var foldables: structureMargin.boxes.filter(box => box.foldable)
    readonly property bool allFolded: foldables.length > 0 && foldables.every(box => box.folded)
    readonly property bool recoveredForClose:
        (!!gone?.recovery && gone.text === current()) || (!!conflict?.recovery && conflict.text === current())
    readonly property bool dirty: !loading && doc !== "" && current() !== base
    readonly property var lineStarts: computeLineStarts(field.text)
    property var visibleLines: []
    property var colorSquares: []       // {position, value, x, y} of the colour values shown
    property alias findText: findField.text
    readonly property alias textField: field
    readonly property alias snippets: snippetSession
    property alias replaceText: replaceField.text

    // What the file is to hold: the buffer without the room nothing was written in.
    function current() {
        const text = Pads.strip(field.text, gaps);
        return text === "" ? "" : text + "\n";
    }

    // Lines of the buffer and of the file, which lacks the virtual ones.
    // Where the user's caret is, once the file and its structure hold what is typed.
    function reportCaret() {
        if (!caretPlaced || loading || dirty || inFlight)
            return;
        let row = 0;
        while (row + 1 < lineStarts.length && lineStarts[row + 1] <= field.cursorPosition)
            row++;
        app.caretAt(fileLine(startLine + row));
    }

    function fileLine(line) {
        return line - virtualLines.filter(index => index < line - startLine).length;
    }

    function bufferLine(line) {
        let index = line - startLine;
        for (const skipped of virtualLines)
            if (skipped <= index)
                index++;
        return startLine + index;
    }

    // The last line of the room after the structure ending at `line`; `line` itself if it has none.
    function roomEnd(line) {
        let end = line - startLine;
        const text = field.text;    // Read once: each read of it copies the whole document.
        const blank = index => text.slice(lineStarts[index],
            index + 1 < lineStarts.length ? lineStarts[index + 1] - 1 : text.length).trim() === "";
        for (let index = end + 1; index < lineStarts.length && blank(index); ++index)
            if (virtualLines.includes(index))
                end = index;
        return startLine + end;
    }

    function addRoom() {
        if (!doc || loading || padding)
            return;
        padding = true;
        const cursor = field.cursorPosition;
        const selected = [field.selectionStart, field.selectionEnd];
        for (const item of Pads.missing(field.text, gaps)) {
            const length = field.length;
            gaps = gaps.map(gap => gap.at >= item.at ? Object.assign({}, gap, {at: gap.at + item.count}) : gap);
            field.insert(item.at, "\n".repeat(item.count));
            // Added at the very end, the cursor would follow; before a heading, it follows it.
            if (item.at === length && cursor === length && selected[0] === selected[1])
                field.cursorPosition = cursor;
        }
        padding = false;
        shownText = field.text;
    }

    function computeLineStarts(text) {
        const starts = [0];
        for (let at = text.indexOf("\n"); at >= 0; at = text.indexOf("\n", at + 1))
            starts.push(at + 1);
        return starts;
    }

    function syntaxKey() {
        return [doc, startLine, field.text].join("\u0000");
    }

    // Ask for the tokens of what is shown. Only the answer to the latest, unchanged text is used.
    function requestSyntax() {
        const key = syntaxKey();
        // Also asked for without the plugin: the syntactic selection needs the tokens.
        if (!doc || loading || key === syntaxSent)
            return;
        syntaxSent = key;
        backend.send("syntax", {doc, start: startLine, base, text: field.text, written: current(),
            token: ++syntaxToken});
    }

    function requestStructures() {
        if (doc && !loading)
            backend.send("structures", {doc, start: startLine, base, text: field.text, written: current(),
                token: ++structureToken});
    }

    function painted(line) {
        return highlight.item?.painted(line) ?? [];
    }

    // --- Syntactic selection ----------------------------------------------------------------

    function positionOf(offset) {
        let low = 0;
        let high = lineStarts.length - 1;
        while (low < high) {
            const middle = Math.ceil((low + high) / 2);
            if (lineStarts[middle] <= offset)
                low = middle;
            else
                high = middle - 1;
        }
        return [startLine + low, offset - lineStarts[low]];
    }

    function offsetOf(position) {
        return lineStarts[position[0] - startLine] + position[1];
    }

    function textRange() {
        return {from: positionOf(field.selectionStart), to: positionOf(field.selectionEnd)};
    }

    function selectedRange() {
        return structural ? selectionHere : textRange();
    }

    function stillSelected() {
        // Compared, not watched: colouring the text also reports it as changed.
        return selectionHere !== null && field.text === selectionText
            && (structural || JSON.stringify(textRange()) === JSON.stringify(selectionHere));
    }

    function hasSelection() {
        return structural || field.selectionStart !== field.selectionEnd;
    }

    // The text between two offsets, as the file holds it: a virtual line goes with its line break.
    function textBetween(from, to, whole) {
        let text = (whole ?? field.text).slice(from, to);
        for (let i = virtualLines.length - 1; i >= 0; --i) {
            const at = lineStarts[virtualLines[i]] - 1;
            if (at >= from && at < to)
                text = text.slice(0, at - from) + text.slice(at - from + 1);
        }
        return text;
    }

    function selectedString() {
        const range = selectedRange();
        return textBetween(offsetOf(range.from), offsetOf(range.to));
    }

    function forgetSelection() {
        selectionStack = [];
        selectionHere = null;
        selectionNode = "";
        structural = false;
        expandToken++;
    }

    function remember() {
        if (!stillSelected())
            forgetSelection();
        selectionStack = selectionStack.concat([{range: selectedRange(), node: selectionNode,
            block: structural}]);
    }

    // Where the painted lines are, and what they are, for their colour.
    function placeStructure() {
        const range = selectionHere;
        if (!structural || !range || range.from[0] < startLine
                || range.to[0] >= startLine + lineStarts.length) {
            structureBox = null;
            return;
        }
        const head = field.positionToRectangle(folds.shown(offsetOf(range.from)));
        const tail = field.positionToRectangle(folds.shown(offsetOf(range.to)));
        const found = structures.find(item => item.first === range.from[0] && item.last === range.to[0]);
        const kind = found?.kind ?? "paragraph";
        const room = kind === "slide" || kind === "section"
            ? field.positionToRectangle(folds.shown(lineStarts[roomEnd(range.to[0]) - startLine])) : tail;
        structureBox = {first: range.from[0], last: range.to[0], kind, top: head.y,
            bottom: Math.max(tail.y + tail.height, room.y + room.height)};
    }

    onStructuralChanged: placeStructure()

    // Runs a text operation on the structure selected: the text is selected only for its time.
    function withText(action) {
        if (!structural) {
            action();
            return;
        }
        const cursor = field.cursorPosition;
        const y = view.contentY;
        acting = true;
        field.select(offsetOf(selectionHere.from), offsetOf(selectionHere.to));
        action();
        const changed = field.text !== selectionText;
        if (!changed) {
            field.deselect();
            field.cursorPosition = cursor;
        }
        acting = false;
        view.contentY = y;
        if (changed)
            structural = false;
    }

    function copySelection() {
        clipboard.text = selectedString();
        clipboard.selectAll();
        clipboard.copy();
    }

    function cutSelection() {
        copySelection();
        deleteSelection();
    }

    function expandSelection() {
        if (!doc || loading || conflict)
            return;
        completions = [];
        snippetSession.end();
        if (!stillSelected())
            forgetSelection();
        const range = selectedRange();
        expandSent = field.text;
        backend.send("expand", {doc, start: startLine, base, text: field.text, written: current(),
            first: range.from, last: range.to, tokens: tokenKey === syntaxKey() ? tokenLines : [], token: ++expandToken});
    }

    function shrinkSelection() {
        if (!stillSelected() || !selectionStack.length)
            return;
        const stack = selectionStack.slice();
        const previous = stack.pop();
        selectionStack = stack;
        expandToken++;
        applyRange(previous.range, previous.node, previous.block);
    }

    // Several whole lines, or a slide, section or block, are selected as a structure.
    function isBlock(range, node) {
        if (node)
            return true;
        const last = offsetOf(range.to);
        return range.to[0] > range.from[0] && range.from[1] === 0
            && (last === field.length || field.text[last] === "\n");
    }

    // A range beyond the lines shown first widens the view to the node it is.
    function applyRange(range, node, block) {
        selectionHere = range;
        selectionNode = node;
        if (range.from[0] >= startLine && range.to[0] < startLine + lineStarts.length) {
            selectRange(range, block ?? isBlock(range, node));
        } else if (node) {
            // The wider view has its own room: the range waits as lines of the file.
            pendingRange = {from: [fileLine(range.from[0]), range.from[1]], to: [fileLine(range.to[0]), range.to[1]]};
            app.showSlide(node);
        }
    }

    function selectRange(range, block) {
        acting = true;
        if (block)
            field.deselect();
        else
            field.select(offsetOf(range.from), offsetOf(range.to));
        acting = false;
        selectionText = field.text;
        selectionHere = range;
        structural = block;
        placeStructure();
        Qt.callLater(folds.reveal);
        if (!block)
            Qt.callLater(ensureVisible);
    }

    function isSelectedStructure(box) {
        return structural && stillSelected()
            && selectionHere.from[0] === box.first && selectionHere.to[0] === box.last;
    }

    // A click in the margin: the whole structure, delimiters included, without moving the view.
    function selectStructure(box) {
        if (!doc || loading || conflict)
            return;
        completions = [];
        snippetSession.end();
        remember();
        expandToken++;
        const next = box.last - startLine + 1;
        const end = next < lineStarts.length ? lineStarts[next] - 1 : field.length;
        const y = view.contentY;
        field.forceActiveFocus();
        selectionNode = box.node;
        selectRange({from: [box.first, 0], to: positionOf(end)}, true);
        view.contentY = y;
    }

    // A slide, section or block is removed by the structure; other text with the blank line it leaves.
    function deleteSelection() {
        if (selectionNode && stillSelected()) {
            app.operate("delete", {ids: [selectionNode]});
            return;
        }
        withText(() => {
            const text = field.text;
            let from = field.selectionStart;
            let to = field.selectionEnd;
            if (from === to)
                return;
            if ((from === 0 || text[from - 1] === "\n") && (to === text.length || text[to] === "\n")) {
                to = Math.min(text.length, to + 1);
                if (text[to] === "\n" && (from === 0 || text[from - 2] === "\n"))
                    to++;
            }
            field.remove(from, to);
        });
    }

    // The selected text, the whole lines holding it and what they have around it.
    function selectedPart() {
        const range = selectedRange();
        const from = offsetOf(range.from);
        const to = offsetOf(range.to);
        const head = field.text.lastIndexOf("\n", from - 1) + 1;
        const end = field.text.indexOf("\n", to);
        const tail = end < 0 ? field.text.length : end;
        // The assistant works on the file: virtual lines are left out.
        const first = positionOf(head)[0] - startLine;
        const last = positionOf(tail)[0] - startLine;
        const lines = field.text.split("\n");
        const real = (a, b) => lines.slice(a, b + 1).filter((line, at) => !virtualLines.includes(a + at));
        const base = real(first, last).join("\n");
        const prefix = field.text.slice(head, from);
        const suffix = field.text.slice(to, tail);
        return {start: fileLine(startLine + first), base: base + "\n",
            text: base.slice(prefix.length, base.length - suffix.length), prefix, suffix};
    }

    // A slide or block is duplicated by the structure, any other selection where it stands.
    function duplicateSelection() {
        if (selectionNode && stillSelected()) {
            app.operate("duplicate", {ids: [selectionNode]});
            return;
        }
        const block = structural;
        withText(() => duplicateText());
        // The copy of a structure stays selected as one.
        if (block) {
            selectionNode = "";
            selectRange(textRange(), true);
        }
    }

    function duplicateText() {
        const text = field.text;
        let from = field.selectionStart;
        let to = field.selectionEnd;
        if (from === to) {
            from = text.lastIndexOf("\n", from - 1) + 1;
            to = text.indexOf("\n", from) < 0 ? text.length : text.indexOf("\n", from);
        }
        const chunk = textBetween(from, to);
        const whole = (from === 0 || text[from - 1] === "\n") && (to === text.length || text[to] === "\n");
        const gap = !whole ? "" : chunk.includes("\n") && !/^\s*([-+*]|\d+[.)])\s/.test(chunk) ? "\n\n" : "\n";
        field.insert(to, gap + chunk);
        field.select(to + gap.length, to + gap.length + chunk.length);
    }

    // Formats of another selection mean nothing for this one.
    function resetSyntax() {
        syntaxSent = "";
        syntaxToken++;
        highlight.item?.reset();
        structures = [];
        structureToken++;
        structureMargin.update();
    }

    // Show lines [start, end) of a document, after saving what is being edited.
    function show(path, start, end, caretLine) {
        whenSaved(() => {
            folds.stash();
            folds.reset();
            doc = path;
            startLine = start;
            loading = true;
            conflict = null;
            gone = null;
            pendingCaret = caretLine === undefined ? null : caretLine;
            backend.send("source", {doc: path, start, end, token: ++token});
        }, "show");
    }

    function clear() {
        whenSaved(() => {
            folds.stash();
            folds.reset();
            doc = "";
            gone = null;
            loading = true;
            gaps = [];
            field.text = "";
            base = "";
            loading = false;
            snippets.end();
            beforeSnippet = null;
            resetSyntax();
        }, "show");
    }

    // Run `action` once the file holds the buffer, in the order asked. A later action of the same
    // `key` replaces an earlier one: only the last view asked for matters.
    function whenSaved(action, key) {
        if (!dirty && !inFlight) {
            action();
            return;
        }
        if (conflict || gone) {
            // The view follows when the conflict is settled; anything else would apply too late.
            if (key !== "show")
                app.report("Not done: settle what the editor shows first.", "warning");
            return;
        }
        afterSave = afterSave.filter(item => !key || item.key !== key).concat([{key, action}]);
        flush();
    }

    function flush() {
        saveTimer.stop();
        if (gone) {
            hold("orphan");
            return;
        }
        if (!dirty || inFlight || conflict)
            return;
        const text = current();
        inFlight = true;
        // With a snippet, the backend keeps the expansion as an undo step of its own.
        const request = {doc, start: startLine, base, text, token, rev: baseRevision,
            generation: backend.course?.generation};
        if (unanswered !== null)
            request.sent = unanswered;
        unanswered = null;
        sent = text;
        saveFailed = false;
        if (beforeSnippet !== null)
            request.before = beforeSnippet;
        backend.send("edit", request);
        beforeSnippet = null;
    }

    function hold(command) {
        backend.send(command, {doc, start: startLine, base, text: current(), token});
    }

    // The file of the document is gone while the buffer holds what it never had.
    function orphan() {
        saveTimer.stop();
        afterSave = [];
        lastSave = null;
        conflict = null;
        gone = {recovery: ""};
        hold("orphan");
    }

    // The file is there again, or its typing is given up.
    function found() {
        if (!gone)
            return;
        gone = null;
        saveFailed = false;
        flush();
    }

    // Give the buffer up: nothing of it is written any more.
    function discard() {
        saveTimer.stop();
        gone = null;
        saveFailed = false;
        base = current();
        afterSave = [];
        conflict = null;
    }

    // The document was renamed: the buffer is that of the file at its new path.
    function retarget(from, to) {
        if (doc !== from)
            return;
        doc = to;
        saveFailed = false;
        requestSyntax();
        requestStructures();
        if (dirty && !inFlight)
            flush();
    }

    function runPending() {
        while (afterSave.length && !dirty && !inFlight) {
            const next = afterSave[0];
            afterSave = afterSave.slice(1);
            next.action();
        }
    }

    // The backend stopped: what was being saved is to be sent again.
    function lost() {
        if (inFlight)
            unanswered = sent;
        inFlight = false;
    }

    function received(event) {
        if (event.type === "source" && event.token === token) {
            const text = event.text.endsWith("\n") ? event.text.slice(0, -1) : event.text;
            loading = true;
            gaps = [];
            folds.folds = [];
            const padded = Pads.pad(text, Pads.load(text, event.gaps));
            field.text = padded.text;
            shownText = field.text;
            gaps = padded.gaps;
            baseRevision = event.rev;
            base = event.text === "" ? "" : text + "\n";
            startLine = event.start;
            loading = false;
            snippets.end();
            beforeSnippet = null;
            saveFailed = false;
            resetSyntax();
            requestSyntax();
            requestStructures();
            const wider = pendingRange;
            pendingRange = null;
            if (!wider)
                forgetSelection();
            placing = true;
            field.cursorPosition = pendingCaret === null ? 0
                : lineStarts[Math.max(0, Math.min(lineStarts.length - 1, bufferLine(pendingCaret) - startLine))];
            placing = false;
            caretPlaced = false;
            pendingCaret = null;
            view.contentY = 0;
            if (wider) {
                const range = {from: [bufferLine(wider.from[0]), wider.from[1]],
                    to: [bufferLine(wider.to[0]), wider.to[1]]};
                selectRange(range, isBlock(range, selectionNode));
            }
            Qt.callLater(ensureVisible);
            Qt.callLater(updateGutter);
        } else if (event.type === "saved" && event.token === token) {
            inFlight = false;
            lastSave = event;
            baseRevision = event.rev;
            base = event.text;
            startLine = event.start;
            if (afterSave.length)
                Qt.callLater(() => { if (dirty) flush(); else runPending(); });
            else if (dirty)
                saveTimer.restart();
        } else if (event.type === "orphaned" && event.token === token && gone) {
            gone = {recovery: event.recovery, text: event.text};
        } else if (event.type === "restored" && event.token === token && gone) {
            gone = null;
            saveFailed = false;
            baseRevision = event.rev;
            base = event.text;
            if (dirty)
                saveTimer.restart();
        } else if (event.type === "unsaved" && event.token === token && event.doc !== doc) {
            // Sent to the path the document just left.
            inFlight = false;
            Qt.callLater(flush);
        } else if (event.type === "unsaved" && event.token === token) {
            inFlight = false;
            afterSave = [];
            saveFailed = true;
            app.notify("Not saved: " + event.message
                + (event.recovery ? " A copy is in " + event.recovery : ""), true);
        } else if (event.type === "conflict" && event.token === token) {
            inFlight = false;
            afterSave = [];
            conflict = event;
        } else if (event.type === "structures" && event.token === structureToken) {
            structures = event.structures;
            structureMargin.update();
            if (folds.follow(structureMargin.boxes))
                refold();
            else
                placeStructure();
        } else if (event.type === "expanded" && event.token === expandToken) {
            if (event.range && field.text === expandSent) {
                remember();
                applyRange({from: event.range.from, to: event.range.to}, event.range.node);
            }
        } else if (event.type === "syntax" && event.token === syntaxToken && syntaxKey() === syntaxSent) {
            tokenLines = event.unavailable ? [] : event.lines;
            tokenKey = event.unavailable ? "" : syntaxSent;
            errorLine = !event.unavailable && event.fresh < event.lines.length ? event.fresh : -1;
            if (event.unavailable)
                highlight.item?.reset();
            else
                highlight.item?.apply(event.lines, event.fresh);
            folds.diagnose();
            Qt.callLater(placeColors);
        } else if (event.type === "markup" && event.token === token) {
            insert(event.text);
        }
    }

    // Drop an unsaved buffer (after a conflict) and take what the file holds.
    function reload() {
        conflict = null;
        afterSave = [];
        base = current();
        app.showSelection();
    }

    function insert(text) {
        field.remove(field.selectionStart, field.selectionEnd);
        const at = field.cursorPosition;
        field.insert(at, text);
        field.cursorPosition = at + text.length;
        field.forceActiveFocus();
    }

    function insertResource(path) {
        if (doc)
            backend.send("markup", {doc, path, token});
    }

    function focusEditor() {
        field.forceActiveFocus();
    }

    // A square in the room the highlighter opens before each colour value.
    function placeColors() {
        const room = 14;
        // Left of the value: in the room opened before it, or in the padding when it starts a line.
        colorSquares = (highlight.item?.colors() ?? []).map(([position, value]) => {
            const at = field.positionToRectangle(position);
            return {position, value, x: at.x - room + 2, y: at.y + (at.height - 10) / 2};
        });
    }

    // The picker writes the value alone, as one undo step: what was typed is saved first, then the
    // colour, the way a snippet is.
    function editColor(square) {
        if (!doc || loading || conflict)
            return;
        completions = [];
        snippetSession.end();
        const path = doc;
        app.pickColor(square.value, chosen => {
            if (chosen === square.value)
                return;
            whenSaved(() => {
                const before = current();
                beforeSnippet = before;
                if (doc !== path || !highlight.item.replace(square.position, square.value, chosen)) {
                    beforeSnippet = null;
                    app.report("The text changed: the colour was not written.", "warning");
                    return;
                }
                flush();
            });
        }, field.mapToItem(null, square.x, square.y));
    }

    // What is drawn over the text, placed again when the text, its width or the folds change.
    // Scrolling moves it all with the view and only asks for other line numbers.
    function updateGutter() {
        folds.apply();
        folds.place();
        structureMargin.update();
        placeStructure();
        placeColors();
        updateNumbers();
    }

    // Line numbers of the file, only for the lines on screen.
    function updateNumbers() {
        const starts = lineStarts;
        // Setting a shorter text moves the view before the line starts have followed it.
        if (starts[starts.length - 1] > field.length)
            return;
        const hidden = folds.hidden();
        const inSight = [];
        for (let i = 0; i < starts.length; ++i)
            if (!hidden.has(i))
                inSight.push(i);
        let low = 0;
        let high = inSight.length - 1;
        while (low < high) {
            const middle = Math.ceil((low + high) / 2);
            if (field.positionToRectangle(starts[inSight[middle]]).y <= view.contentY)
                low = middle;
            else
                high = middle - 1;
        }
        const result = [];
        for (let at = low; at < inSight.length; ++at) {
            const i = inSight[at];
            const y = field.positionToRectangle(starts[i]).y;
            if (y > view.contentY + view.height)
                break;
            // A line the file does not have yet shows the number it would get.
            let from = i;
            while (virtualLines.includes(i) && virtualLines.includes(from - 1))
                from--;
            result.push({number: fileLine(startLine + i) + 1 + i - from, y});
        }
        visibleLines = result;
    }

    // After folding or opening: the lines move, the view stays where it was as far as it can.
    function refold() {
        const y = view.contentY;
        updateGutter();
        view.contentY = Math.max(0, Math.min(y, view.contentHeight - view.height));
    }

    Folding {
        id: folds
        editor: root
        field: root.textField
        plugin: highlight.item
    }

    function ensureVisible() {
        const cursor = field.cursorRectangle;
        if (cursor.y < view.contentY)
            view.contentY = Math.max(0, cursor.y - 4);
        else if (cursor.y + cursor.height > view.contentY + view.height)
            view.contentY = cursor.y + cursor.height - view.height + 4;
    }

    function indentSelection(outdent) {
        const starts = lineStarts;
        const from = field.selectionStart;
        const to = field.selectionEnd;
        for (let i = starts.length - 1; i >= 0; --i) {
            const next = i + 1 < starts.length ? starts[i + 1] : field.length + 1;
            if (next <= from || starts[i] > Math.max(from, to - 1))
                continue;
            if (!outdent)
                field.insert(starts[i], "  ");
            else {
                const spaces = field.getText(starts[i], starts[i] + 2);
                const count = spaces === "  " ? 2 : spaces.startsWith(" ") ? 1 : 0;
                field.remove(starts[i], starts[i] + count);
            }
        }
    }

    // Keep the indentation and continue lists; an empty item ends the list.
    function newLine() {
        field.remove(field.selectionStart, field.selectionEnd);
        const at = field.cursorPosition;
        const before = field.getText(0, at);
        const line = before.slice(before.lastIndexOf("\n") + 1);
        const item = /^(\s*)([-+*]|(\d+)([.)]))(\s+)(.*)$/.exec(line);
        if (item && !item[6]) {
            field.remove(at - line.length, at);
            field.insert(at - line.length, "\n");
            return;
        }
        let prefix = /^\s*/.exec(line)[0];
        if (item)
            prefix = item[1] + (item[3] ? (Number(item[3]) + 1) + item[4] : item[2]) + item[5];
        field.insert(at, "\n" + prefix);
    }

    // --- Completion -----------------------------------------------------------------------------

    property var completions: []
    property int completionIndex: 0
    property int completionFrom: 0

    function complete(explicit) {
        const at = field.cursorPosition;
        const before = field.getText(Math.max(0, at - 120), at);
        const line = before.slice(before.lastIndexOf("\n") + 1);
        const known = backend.completions;
        let found = null;
        let prefix = "";
        if ((found = /\{\{<\s*([\w-]*)$/.exec(line))) {
            prefix = found[1];
            completions = known.shortcodes.filter(name => name.startsWith(prefix))
                .map(name => ({label: name, insert: name + " >}}", back: 4}));
        } else if ((found = /^\s*:{3,}\s*(\{?\.?[\w-]*)$/.exec(line))
                && /^[\n\u2029]?$/.test(field.getText(at, at + 1))) {      // not inside braces already closed
            prefix = found[1];
            const needle = prefix.replace(/^\{?\.?/, "");
            const snippets = [
                {label: "columns", insert: "{.columns}\n\n::: {.column width=\"50%\"}\n\n:::\n\n::: {.column width=\"50%\"}\n\n:::\n\n:::"},
                {label: "column", insert: "{.column width=\"50%\"}\n\n:::"},
                {label: "fragment", insert: "{.fragment}\n\n:::"},
                {label: "incremental", insert: "{.incremental}\n\n:::"},
                {label: "notes", insert: "{.notes}\n\n:::"},
                {label: "r-stack", insert: "{.r-stack}\n\n:::"},
                {label: "r-fit-text", insert: "{.r-fit-text}\n\n:::"},
                {label: "quiz", insert: "{.quiz}\n\n- A\n- [B]{.correct}\n\n::: {.answer}\n\n:::\n\n:::"}
            ];
            const listed = snippets.map(item => item.label);
            completions = snippets.concat(known.classes.filter(name => !listed.includes(name))
                    .map(name => ({label: name, insert: "{." + name + "}\n\n:::"})))
                .filter(item => item.label.startsWith(needle));
        } else if ((found = /\{[^{}<>]*\.([\w-]*)$/.exec(line))) {
            prefix = found[1];
            completions = known.classes.filter(name => name.startsWith(prefix))
                .map(name => ({label: name, insert: name}));
        } else if (explicit) {
            prefix = /[\w-]*$/.exec(line)[0];
            completions = [
                {label: "New slide", insert: "## \n<!-- title:  -->\n\n", back: 19},
                {label: "Columns", insert: ":::: {.columns}\n\n::: {.column width=\"50%\"}\n\n:::\n\n::: {.column width=\"50%\"}\n\n:::\n\n::::\n"},
                {label: "Fragment", insert: "::: {.fragment}\n\n:::\n"},
                {label: "Speaker notes", insert: "::: {.notes}\n\n:::\n"},
                {label: "Code block", insert: "```{.python}\n\n```\n"},
                {label: "Image", insert: "![](){width=\"80%\"}", back: 14},
                {label: "Video", insert: "{{< video  >}}", back: 4},
                {label: "Coloured span", insert: "[]{.green}", back: 9},
                {label: "Background image", insert: "{image=}", back: 1}
            ];
            prefix = "";
        } else {
            completions = [];
        }
        completionFrom = at - prefix.length;
        completionIndex = 0;
        // Do not offer what is already typed.
        if (!explicit && completions.length === 1 && completions[0].label === prefix)
            completions = [];
    }

    function accept(index) {
        const item = completions[index];
        completions = [];
        if (!item)
            return;
        field.remove(completionFrom, field.cursorPosition);
        field.insert(completionFrom, item.insert);
        field.cursorPosition = completionFrom + item.insert.length - (item.back || 0);
    }

    // --- Search ---------------------------------------------------------------------------------

    function matchPattern() {
        const query = findField.text;
        if (!query)
            return null;
        return new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"),
            query === query.toLowerCase() ? "gi" : "g");
    }

    function findNext(backwards) {
        const pattern = matchPattern();
        if (!pattern)
            return;
        const found = [];
        let match;
        while ((match = pattern.exec(field.text)))
            found.push(match.index);
        if (!found.length)
            return;
        let index = backwards ? found.filter(at => at < field.selectionStart).pop()
            : found.find(at => at >= field.selectionEnd);
        if (index === undefined)
            index = backwards ? found[found.length - 1] : found[0];
        field.select(index, index + findField.text.length);
        Qt.callLater(ensureVisible);
    }

    function replaceOne() {
        const pattern = matchPattern();
        if (pattern && pattern.test(field.selectedText) && field.selectedText.length === findField.text.length) {
            const at = field.selectionStart;
            field.remove(at, field.selectionEnd);
            field.insert(at, replaceField.text);
            field.cursorPosition = at + replaceField.text.length;
        }
        findNext(false);
    }

    function replaceAll() {
        const pattern = matchPattern();
        if (!pattern)
            return;
        const found = [];
        for (let match = pattern.exec(field.text); match; match = pattern.exec(field.text))
            found.push(match);
        for (const match of found.reverse()) {
            if (match[0] === replaceField.text)
                continue;
            field.remove(match.index, match.index + match[0].length);
            field.insert(match.index, replaceField.text);
        }
    }

    function openSearch() {
        search.visible = true;
        if (field.selectedText && !field.selectedText.includes("\u2029"))
            findField.text = field.selectedText;
        findField.forceActiveFocus();
        findField.selectAll();
    }

    onDirtyChanged: if (dirty && !inFlight) saveTimer.restart()

    Timer {
        id: syntaxTimer
        interval: 80
        onTriggered: {
            root.requestSyntax();
            root.requestStructures();
        }
    }

    Timer {
        id: saveTimer
        interval: 600
        onTriggered: root.flush()
    }

    Rectangle {
        z: -1
        anchors.fill: parent
        anchors.margins: -Shared.Config.compactSpacing
        color: Shared.Config.surfaceWork
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Shared.Config.compactSpacing

        Item {
            id: toolbar
            Layout.fillWidth: true
            implicitHeight: Shared.Config.tabHeight
            Rectangle {
                anchors.fill: parent
                anchors.margins: -Shared.Config.compactSpacing
                anchors.bottomMargin: 0
                color: Shared.Config.surfaceHeader
            }
            // As in Knowledge: the name is read, a button shown under the pointer renames it.
            Row {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: Shared.Config.compactSpacing
                visible: !nameField.visible
                HoverHandler { id: nameHover }
                Shared.Caption {
                    objectName: "slideName"
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(0, Math.min(implicitWidth, Math.min(lines.x, actions.x)
                        - Shared.Config.controlSpacing - (rename.visible ? rename.width + parent.spacing : 0)))
                    text: nameField.subject?.text ?? ""
                    color: nameField.subject?.untitled ? Shared.Config.textSecondary : Shared.Config.textPrimary
                    font.bold: true
                    TapHandler { onDoubleTapped: nameField.begin() }
                }
                Shared.PopupActionButton {
                    id: rename
                    objectName: "renameSlide"
                    visible: nameField.subject?.editable === true
                    compact: true
                    quiet: true
                    glyph: "󰏫"
                    tooltip: "Rename"
                    opacity: nameHover.hovered || hovered || down || visualFocus ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Shared.Config.feedbackDuration } }
                    onClicked: nameField.begin()
                }
            }
            Shared.NameField {
                id: nameField
                objectName: "slideNameField"
                property bool open: false
                function begin() {
                    if (!subject?.editable)
                        return;
                    open = true;
                    forceActiveFocus();
                }
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, lines.x - Shared.Config.controlSpacing)
                visible: open
                subject: root.doc ? root.app.selectedName : null
                font.bold: true
                onEditedChanged: if (!edited) open = false
                onRenamed: (subject, value) => root.app.renameNode(subject, value)
                onDone: root.focusEditor()
            }
            // Centred on the whole pane, narrowed by the actions when it has to be.
            Shared.Caption {
                id: lines
                anchors.centerIn: parent
                width: Math.max(0, Math.min(implicitWidth, 2 * (actions.x - Shared.Config.controlSpacing
                    - parent.width / 2)))
                elide: Text.ElideMiddle
                text: root.doc ? root.app.documentLabel(root.doc) + " · lines " + (root.startLine + 1)
                    + "–" + (root.startLine + root.lineStarts.length - root.virtualLines.length) : "No selection"
                color: Shared.Config.textSecondary
            }
            RowLayout {
                id: actions
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Shared.Config.compactSpacing
                Shared.Caption {
                    // In a narrow column only a problem is told.
                    visible: toolbar.width >= 420 || !!root.conflict || !!root.gone || root.saveFailed && root.dirty
                    text: root.conflict ? "Conflict" : root.gone ? "File removed" : root.saveFailed && root.dirty ? "Not saved" : root.dirty || root.inFlight ? "Saving…" : root.doc ? "Saved" : ""
                    color: root.conflict || root.gone || root.saveFailed && root.dirty ? Shared.Config.danger : Shared.Config.textMuted
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰕌"
                    tooltip: "Undo (Ctrl+Z)"
                    enabled: root.backend.canUndo || root.dirty
                    onClicked: root.app.undo(false)
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰑎"
                    tooltip: "Redo (Ctrl+Shift+Z)"
                    enabled: root.backend.canRedo
                    onClicked: root.app.undo(true)
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰑐"
                    tooltip: "Render again, without running code cells (F5)"
                    onClicked: root.app.render()
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "\ueb2c"
                    tooltip: "Render with execution: run the code cells, this once"
                    enabled: root.doc !== ""
                    onClicked: root.app.renderWithExecution()
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰍉"
                    tooltip: "Find and replace (Ctrl+F)"
                    enabled: root.open
                    onClicked: root.openSearch()
                }
                Shared.PopupActionButton {
                    visible: folds.available
                    compact: true
                    quiet: true
                    glyph: root.allFolded ? "\ueb95" : "\ueac5"
                    tooltip: root.allFolded ? "Unfold all code" : "Fold all code"
                    enabled: root.foldables.length > 0
                    onClicked: folds.all(root.foldables, !root.allFolded)
                }
                Shared.ExpandButton {
                    objectName: "maximizeEditor"
                    compact: true
                    expanded: root.app.workMaximized === "lower"
                    onClicked: root.app.maximizePane("editor")
                }
                Shared.PopupActionButton {
                    objectName: "foldEditor"
                    compact: true
                    quiet: true
                    glyph: root.open ? "\udb80\udd40" : "\udb80\udd43"
                    tooltip: root.open ? "Fold the editor" : "Unfold the editor"
                    onClicked: root.app.foldPane("editor")
                }
            }
        }

        RowLayout {
            id: search
            visible: false
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing
            function close() {
                visible = false;
                field.forceActiveFocus();
            }
            Shared.ThemeField {
                id: findField
                Layout.fillWidth: true
                placeholderText: "Find"
                onAccepted: root.findNext(false)
                Keys.onEscapePressed: search.close()
            }
            Shared.ThemeField {
                id: replaceField
                Layout.fillWidth: true
                placeholderText: "Replace with"
                onAccepted: root.replaceOne()
                Keys.onEscapePressed: search.close()
            }
            Shared.PopupActionButton { compact: true; glyph: "󰁝"; tooltip: "Previous"; onClicked: root.findNext(true) }
            Shared.PopupActionButton { compact: true; glyph: "󰁅"; tooltip: "Next"; onClicked: root.findNext(false) }
            Shared.PopupActionButton { compact: true; text: "Replace"; onClicked: root.replaceOne() }
            Shared.PopupActionButton { compact: true; text: "All"; onClicked: root.replaceAll() }
            Shared.PopupActionButton { compact: true; quiet: true; glyph: "󰅖"; tooltip: "Close"; onClicked: search.close() }
        }

        Rectangle {
            visible: root.open && root.conflict !== null
            Layout.fillWidth: true
            implicitHeight: notice.implicitHeight + 12
            color: Shared.Config.dangerSurface
            RowLayout {
                id: notice
                anchors.fill: parent
                anchors.margins: 6
                Shared.Caption {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "These lines changed outside the application. Your text was not written; a copy is in "
                        + (root.conflict?.recovery ?? "")
                }
                Shared.PopupActionButton {
                    compact: true
                    text: "Copy my text"
                    onClicked: {
                        clipboard.text = root.current();
                        clipboard.selectAll();
                        clipboard.copy();
                    }
                }
                Shared.PopupActionButton { compact: true; text: "Load the file"; onClicked: root.reload() }
            }
        }

        Rectangle {
            objectName: "goneNotice"
            visible: root.open && root.gone !== null
            Layout.fillWidth: true
            implicitHeight: lost.implicitHeight + 12
            color: Shared.Config.dangerSurface
            ColumnLayout {
                id: lost
                anchors.fill: parent
                anchors.margins: 6
                Shared.Caption {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "This file was removed or moved. Your typing is in no file of the project; a copy is in "
                        + (root.gone?.recovery || "…")
                }
                RowLayout {
                    Layout.alignment: Qt.AlignRight
                    Shared.PopupActionButton {
                        compact: true
                        text: "Copy my text"
                        onClicked: {
                            clipboard.text = root.current();
                            clipboard.selectAll();
                            clipboard.copy();
                        }
                    }
                    Shared.PopupActionButton {
                        compact: true
                        text: "Write the file again"
                        onClicked: root.hold("restore")
                    }
                    Shared.PopupActionButton {
                        compact: true
                        text: "Close without it"
                        onClicked: root.app.abandon()
                    }
                }
            }
        }

        Item {
            visible: root.open
            Layout.fillWidth: true
            Layout.fillHeight: true

            Item {
                id: gutter
                width: (String(root.startLine + root.lineStarts.length).length + 1) * 8 + 4
                height: parent.height
                clip: true
                Repeater {
                    // A count: scrolling moves the same numbers instead of making new ones.
                    model: root.visibleLines.length
                    delegate: Shared.Caption {
                        required property int index
                        readonly property var line: root.visibleLines[index] ?? ({number: "", y: 0})
                        y: line.y - view.contentY
                        width: gutter.width - 8
                        horizontalAlignment: Text.AlignRight
                        text: line.number
                        color: Shared.Config.textDim
                        font.pixelSize: Shared.Config.popupFontCaption
                        height: 17
                    }
                }
            }

            StructureMargin {
                id: structureMargin
                objectName: "structureMargin"
                z: 1
                height: parent.height
                editor: root
                view: view
                field: field
                lanesX: gutter.width
            }

            Flickable {
                id: view
                anchors.left: gutter.right
                anchors.leftMargin: structureMargin.lanes * structureMargin.laneWidth
                anchors.right: parent.right
                height: parent.height
                clip: true
                contentWidth: width
                contentHeight: field.height
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                // Only watches the pointer: the editor keeps every click.
                HoverHandler {
                    onPointChanged: if (hovered)
                        structureMargin.travel(point.position.y - view.contentY)
                }
                onContentYChanged: root.updateNumbers()

                Item {
                    z: 1
                    Repeater {
                        model: root.colorSquares
                        delegate: Rectangle {
                            id: square
                            required property var modelData
                            readonly property var read: Notation.parse(modelData.value)
                            objectName: "colorSquare:" + modelData.value
                            x: modelData.x
                            y: modelData.y
                            width: 10
                            height: 10
                            color: read ? Qt.rgba(read.r, read.g, read.b, read.a) : "transparent"
                            border.width: 1
                            border.color: Shared.Config.textSecondary
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -2
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.editColor(square.modelData)
                            }
                        }
                    }
                }
                onHeightChanged: Qt.callLater(root.updateGutter)

                // What stands for the lines of a folded structure; it is pointed at and clicked as its
                // guide would be.
                Item {
                    z: 1
                    Repeater {
                        model: folds.chips.length
                        delegate: Rectangle {
                            id: chip
                            required property int index
                            readonly property var modelData: folds.chips[index]
                                ?? ({x: 0, y: 0, height: 0, at: -1, first: -1, last: -1, line: 0, count: 0,
                                    error: false})
                            readonly property bool current: root.structureBox?.first === modelData.first
                                && root.structureBox?.last === modelData.last
                                || structureMargin.hovered !== null
                                    && structureMargin.hovered === structureMargin.foldedAt(modelData.at)
                            objectName: "fold:" + modelData.line
                            x: Math.min(modelData.x, view.width - width - 4)
                            y: modelData.y + 1
                            width: hiddenCount.implicitWidth + 10
                            height: modelData.height - 2
                            radius: Shared.Config.controlRadius
                            color: Shared.Config.surfaceRaised
                            border.color: current
                                ? structureMargin.colour(structureMargin.foldedAt(modelData.at)?.kind) : "transparent"
                            Shared.Caption {
                                id: hiddenCount
                                anchors.centerIn: parent
                                text: "⋯ " + chip.modelData.count + (chip.modelData.count > 1 ? " lines" : " line")
                                color: chip.modelData.error ? Shared.Config.danger : Shared.Config.textMuted
                                font.pixelSize: Shared.Config.popupFontMini
                            }
                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onEntered: structureMargin.point(structureMargin.foldedAt(chip.modelData.at))
                                onExited: structureMargin.release()
                                onClicked: mouse => structureMargin.act(structureMargin.foldedAt(chip.modelData.at),
                                    mouse.button, this, mouse.x, mouse.y)
                            }
                        }
                    }
                }

                // The lines of the structure pointed at in the margin, behind the text.
                Rectangle {
                    readonly property var box: structureMargin.hovered
                    visible: box !== null
                    y: box?.top ?? 0
                    width: view.width
                    height: box ? box.bottom - box.top : 0
                    color: box ? structureMargin.colour(box.kind) : "transparent"
                    opacity: 0.08
                }

                // The structure selected, painted over its whole width.
                Rectangle {
                    visible: root.structureBox !== null
                    y: root.structureBox?.top ?? 0
                    width: view.width
                    height: root.structureBox ? root.structureBox.bottom - root.structureBox.top : 0
                    color: root.structureBox ? structureMargin.colour(root.structureBox.kind) : "transparent"
                    opacity: 0.2
                }

                TextEdit {
                    id: field
                    width: view.width - 10
                    // Room for the square of a colour value that starts a line, and clear of the
                    // triangles of the margin.
                    leftPadding: 14
                    height: Math.max(implicitHeight, view.height)
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    readOnly: root.doc === "" || root.loading || root.conflict !== null
                    selectByMouse: true
                    persistentSelection: true
                    color: Shared.Config.text
                    selectionColor: Shared.Config.accentSurface
                    selectedTextColor: Shared.Config.textPrimary
                    font.family: Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontBody
                    onWidthChanged: Qt.callLater(root.updateGutter)
                    onTextChanged: {
                        // Colouring and folding report the text as changed too: only the lines may
                        // have moved.
                        if (text === root.shownText) {
                            Qt.callLater(root.updateGutter);
                            return;
                        }
                        if (!root.loading)
                            folds.textChanged(root.shownText, text, root.padding);
                        if (!root.loading && !root.padding) {
                            root.gaps = Pads.moved(text, root.gaps,
                                Snippets.change(root.shownText, text, cursorPosition));
                            Qt.callLater(root.addRoom);
                        }
                        root.shownText = text;
                        if (root.structural && !root.acting && text !== root.selectionText)
                            root.structural = false;
                        snippetSession.textChanged();
                        if (root.saveFailed || root.gone)
                            saveTimer.restart();
                        Qt.callLater(root.updateGutter);
                        if (!root.loading)
                            syntaxTimer.restart();
                    }
                    onCursorRectangleChanged: if (activeFocus) root.ensureVisible()
                    // A click in the source leaves the structure, even where the cursor already is.
                    PointHandler {
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onActiveChanged: if (active)
                            root.structural = false
                    }
                    // Moving the cursor leaves the structure.
                    onCursorPositionChanged: {
                        if (!root.acting) {
                            root.structural = false;
                            Qt.callLater(folds.reveal);
                        }
                        snippetSession.cursorMoved();
                        if (!root.loading && !root.padding && !root.placing && !root.acting) {
                            root.caretPlaced = true;
                            Qt.callLater(root.reportCaret);
                        }
                        if (root.completions.length && cursorPosition < root.completionFrom)
                            root.completions = [];
                    }
                    onActiveFocusChanged: if (!activeFocus) root.flush()
                    onSelectionStartChanged: if (!root.acting) Qt.callLater(folds.reveal)
                    onSelectionEndChanged: if (!root.acting) Qt.callLater(folds.reveal)

                    Keys.onPressed: event => {
                        const control = event.modifiers & Qt.ControlModifier;
                        const open = root.completions.length > 0;
                        event.accepted = true;
                        // On a folded header with nothing selected, a command takes the structure.
                        if (control && !root.hasSelection() && (event.key === Qt.Key_C
                                || event.key === Qt.Key_X || event.key === Qt.Key_D)) {
                            const box = folds.headed(structureMargin.boxes, cursorPosition);
                            if (box)
                                root.selectStructure(box);
                        }
                        if (!readOnly && folds.key(event))
                            return;
                        if (open && (event.key === Qt.Key_Down || event.key === Qt.Key_Up)) {
                            const step = event.key === Qt.Key_Down ? 1 : -1;
                            root.completionIndex = (root.completionIndex + step + root.completions.length)
                                % root.completions.length;
                        } else if (open && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                                || event.key === Qt.Key_Tab)) {
                            root.accept(root.completionIndex);
                        } else if (event.key === Qt.Key_Escape) {
                            if (open)
                                root.completions = [];
                            else if (snippetSession.active)
                                snippetSession.end();
                            else if (root.structural)
                                root.structural = false;
                            else if (search.visible)
                                search.close();
                            else
                                root.app.focusTree();
                        } else if ((event.modifiers & Qt.AltModifier) && (event.modifiers & Qt.ShiftModifier)
                                && (event.key === Qt.Key_Right || event.key === Qt.Key_Left)) {
                            if (event.key === Qt.Key_Right)
                                root.expandSelection();
                            else
                                root.shrinkSelection();
                        } else if (root.hasSelection() && control && event.key === Qt.Key_C) {
                            root.copySelection();
                        } else if (!readOnly && root.hasSelection() && control && event.key === Qt.Key_X) {
                            // A structure leaves with its blank line, other text just leaves.
                            if (root.structural) {
                                root.cutSelection();
                            } else {
                                root.copySelection();
                                remove(selectionStart, selectionEnd);
                            }
                        } else if (!readOnly && control && event.key === Qt.Key_D) {
                            root.duplicateSelection();
                        } else if (!readOnly && !control && (event.key === Qt.Key_Delete
                                || event.key === Qt.Key_Backspace) && (root.structural
                                || root.selectionNode && root.stillSelected())) {
                            root.deleteSelection();
                        } else if (control && event.key === Qt.Key_Z) {
                            // One history for typing and structural edits, kept by the backend.
                            root.app.undo(event.modifiers & Qt.ShiftModifier);
                        } else if (control && event.key === Qt.Key_Y) {
                            root.app.undo(true);
                        } else if (control && event.key === Qt.Key_S) {
                            root.flush();
                        } else if (control && (event.key === Qt.Key_F || event.key === Qt.Key_H)) {
                            root.openSearch();
                        } else if (control && event.key === Qt.Key_Space) {
                            root.complete(true);
                        } else if (!readOnly && event.key === Qt.Key_Tab) {
                            if (snippetSession.tab())
                                root.flush();
                            else if (selectionStart === selectionEnd)
                                insert(cursorPosition, "  ");
                            else
                                root.indentSelection(false);
                        } else if (!readOnly && event.key === Qt.Key_Backtab) {
                            if (!snippetSession.previous())
                                root.indentSelection(true);
                        } else if (!readOnly && !control && (event.key === Qt.Key_Return
                                || event.key === Qt.Key_Enter) && !(event.modifiers & Qt.ShiftModifier)) {
                            root.newLine();
                        } else {
                            event.accepted = false;
                        }
                    }
                    Keys.onReleased: event => {
                        if (event.text && !(event.modifiers & Qt.ControlModifier)
                                && event.key !== Qt.Key_Return && event.key !== Qt.Key_Tab
                                && event.key !== Qt.Key_Escape)
                            root.complete(false);
                    }
                }
            }

            SnippetSession {
                id: snippetSession
                field: root.textField
                onExpanding: if (root.beforeSnippet === null) root.beforeSnippet = root.current()
            }

            Loader {
                id: highlight
                source: "Highlight.qml"
                onLoaded: {
                    item.editor = field.textDocument;
                    Qt.callLater(root.placeColors);
                    root.syntaxSent = "";
                    root.requestSyntax();
                }
            }

            // Files dropped from another application.
            DropArea {
                anchors.fill: view
                onDropped: drop => {
                    if (!root.doc || !drop.hasUrls)
                        return;
                    const files = drop.urls.map(url => decodeURIComponent(String(url).replace(/^file:\/\//, "")));
                    field.cursorPosition = field.positionAt(drop.x, drop.y + view.contentY);
                    root.backend.send("import", {doc: root.doc, files, token: root.token});
                    drop.accept();
                }
            }

            Rectangle {
                visible: root.completions.length > 0
                x: Math.min(view.x + field.cursorRectangle.x, parent.width - width)
                y: {
                    const below = field.cursorRectangle.y - view.contentY + field.cursorRectangle.height;
                    return below + height > parent.height ? below - field.cursorRectangle.height - height : below;
                }
                width: 220
                height: Math.min(8, root.completions.length) * 22 + 2
                color: Shared.Config.surfaceRaised
                border.color: Shared.Config.border
                ListView {
                    anchors.fill: parent
                    anchors.margins: 1
                    clip: true
                    model: root.completions
                    currentIndex: root.completionIndex
                    onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
                    delegate: Rectangle {
                        id: choice
                        required property var modelData
                        required property int index
                        width: ListView.view.width
                        height: 22
                        color: index === root.completionIndex ? Shared.Config.accentSurface : "transparent"
                        Shared.Caption {
                            x: 6
                            width: parent.width - 12
                            height: parent.height
                            text: choice.modelData.label
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: root.accept(choice.index)
                        }
                    }
                }
            }
        }
    }

    // Position under a point of this pane, for a resource dragged over the editor.
    function dropResourceAt(item, x, y, path) {
        const local = item.mapToItem(field, x, y);
        const inside = item.mapToItem(view, x, y);
        if (!doc || inside.x < 0 || inside.y < 0 || inside.x > view.width || inside.y > view.height)
            return false;
        field.cursorPosition = field.positionAt(local.x, local.y);
        insertResource(path);
        return true;
    }

    // What is copied goes through here, without the virtual lines.
    TextEdit {
        id: clipboard
        visible: false
        textFormat: TextEdit.PlainText
    }
}
