import QtQuick
import "Snippets.js" as Snippets

// The structures folded in the editor. Only the sight changes: the plugin hides the lines after the
// first one, the buffer keeps them all, so copying, saving and undo see the whole structure.
// A fold is {at, to (offsets of its first line and of its end), kind, error (hidden when folded)}.
QtObject {
    id: root

    required property var editor        // the EditorPane
    required property var field         // its TextEdit
    property var plugin: null           // the Highlight loaded, which hides the lines
    readonly property bool available: plugin?.foldable ?? false
    property var folds: []
    property var chips: []              // {x, y, height, at, line, count, error, closing}
    // Folds of the views left, by document: found again by their text, so that a change made
    // meanwhile is never hidden.
    property var kept: ({})
    property bool restoring: false

    function lineOf(offset) {
        return editor.positionOf(offset)[0] - editor.startLine;
    }

    function headEnd(fold) {
        const next = lineOf(fold.at) + 1;
        return next < editor.lineStarts.length ? editor.lineStarts[next] - 1 : field.length;
    }

    // Lines and offsets of each fold, found once: every guide and line number asks for them.
    readonly property var spans: folds.map(fold => ({first: lineOf(fold.at), last: lineOf(fold.to),
        head: headEnd(fold), to: fold.to}))

    // The same without nesting, in order: what a position is in is then found by halves.
    readonly property var covered: {
        const result = [];
        for (const span of spans.slice().sort((a, b) => a.head - b.head)) {
            const outer = result[result.length - 1];
            if (outer && span.head <= outer.to) {
                outer.to = Math.max(outer.to, span.to);
                outer.last = Math.max(outer.last, span.last);
            } else {
                result.push(Object.assign({}, span));
            }
        }
        return result;
    }

    // The last of them starting before `value` of `key`, or undefined.
    function before(key, value) {
        let low = 0;
        let high = covered.length;
        while (low < high) {
            const middle = (low + high) >> 1;
            if (covered[middle][key] < value)
                low = middle + 1;
            else
                high = middle;
        }
        return covered[low - 1];
    }

    // Is the buffer line out of sight?
    function hides(index) {
        const span = before("first", index);
        return span !== undefined && index <= span.last;
    }

    // All of them at once, for what goes through every line.
    function hidden() {
        const result = new Set();
        for (const span of covered)
            for (let index = span.first + 1; index <= span.last; ++index)
                result.add(index);
        return result;
    }

    // Where to draw what belongs to an offset: the end of the header when it is folded away.
    function shown(offset) {
        const span = before("head", offset);
        return span !== undefined && offset <= span.to ? span.head : offset;
    }

    function folded(box) {
        const at = editor.lineStarts[box.first - editor.startLine];
        return folds.find(fold => fold.at === at && fold.kind === box.kind) ?? null;
    }

    function foldable(box) {
        return available && box.kind !== "paragraph" && box.last > box.first;
    }

    // The margin box folded on the line of an offset.
    function headed(boxes, offset) {
        const line = editor.positionOf(offset)[0];
        return boxes.find(box => box.first === line && folded(box)) ?? null;
    }

    function endOf(line) {
        const next = line - editor.startLine + 1;
        return next < editor.lineStarts.length ? editor.lineStarts[next] - 1 : field.length;
    }

    // Does the fold hide the line where Q2 stops at an error?
    function broken(fold) {
        const line = editor.errorLine;
        // No error, nothing to compare the whole text for.
        return line >= 0 && line > lineOf(fold.at) && line <= lineOf(fold.to)
            && editor.tokenKey === editor.syntaxKey();
    }

    function foldOf(box) {
        const fold = {at: editor.lineStarts[box.first - editor.startLine], to: endOf(box.last), kind: box.kind};
        return Object.assign(fold, {error: broken(fold)});
    }

    function toggle(box) {
        const present = folded(box);
        if (present) {
            folds = folds.filter(fold => fold !== present);
            editor.refold();
        } else if (foldable(box)) {
            close([box]);
        }
    }

    // The header button: every structure shown at once, or none.
    function all(boxes, fold) {
        if (fold) {
            close(boxes.filter(box => foldable(box) && !folded(box)));
        } else {
            folds = [];
            editor.refold();
        }
    }

    function close(boxes) {
        editor.snippets.end();
        editor.completions = [];
        folds = folds.concat(boxes.map(box => foldOf(box)));
        // The cursor and the selections leave what is now hidden.
        const away = position => shown(position) !== position;
        if (editor.structural && away(editor.offsetOf(editor.selectionHere.from)))
            editor.structural = false;
        editor.acting = true;
        if (away(field.cursorPosition) || away(field.selectionStart) || away(field.selectionEnd)) {
            const target = shown(field.cursorPosition);
            field.deselect();
            field.cursorPosition = target;
        }
        editor.acting = false;
        editor.refold();
    }

    // Open what holds the cursor, an end of the selection or the structure selected: a search
    // result or a structure reached from elsewhere is shown.
    function reveal() {
        if (editor.acting || !folds.length)
            return;
        const selected = field.selectionStart !== field.selectionEnd;
        const start = editor.structural && editor.selectionHere
            ? editor.offsetOf(editor.selectionHere.from) : null;
        const open = folds.filter(fold => {
            const head = headEnd(fold);
            const inside = position => position > head && position <= fold.to;
            if (start !== null && inside(start))
                return true;
            // A whole header line selected with its break does not reach into the fold.
            return selected ? inside(field.selectionStart) || inside(field.selectionEnd - 1) && inside(field.selectionEnd)
                : inside(field.cursorPosition);
        });
        if (!open.length)
            return;
        folds = folds.filter(fold => !open.includes(fold));
        editor.refold();
        editor.ensureVisible();
    }

    // Keys that would step into hidden lines, or join them to a line in sight.
    function key(event) {
        if (!folds.length || field.selectionStart !== field.selectionEnd && !(event.modifiers & Qt.ShiftModifier))
            return false;
        const at = field.cursorPosition;
        const shift = event.modifiers & Qt.ShiftModifier;
        const head = folds.find(fold => headEnd(fold) === at);
        const tail = folds.find(fold => fold.to + 1 === at);
        if (head && event.key === Qt.Key_Delete || tail && event.key === Qt.Key_Backspace) {
            folds = folds.filter(fold => fold !== (event.key === Qt.Key_Delete ? head : tail));
            editor.refold();
            return true;
        }
        let target = -1;
        if (event.key === Qt.Key_Right && head)
            target = Math.min(field.length, Math.max(...folds.filter(fold => headEnd(fold) === at)
                .map(fold => fold.to)) + 1);
        else if (event.key === Qt.Key_Left && tail)
            target = shown(tail.to);
        else
            return false;
        if (target > field.length || event.key === Qt.Key_Right && shown(target) !== target)
            return true;
        if (shift)
            field.moveCursorSelection(target);
        else
            field.cursorPosition = target;
        return true;
    }

    // Follow an edit. One that reaches into hidden lines, or removes the header, opens the fold;
    // the room added after slides is not one.
    function textChanged(before, after, padding) {
        if (!folds.length || before === after)
            return;
        const edit = Snippets.change(before, after, field.cursorPosition);
        const delta = edit.inserted - edit.removed;
        const last = edit.at + edit.removed;
        folds = folds.map(fold => {
            const end = before.indexOf("\n", fold.at);
            const head = end < 0 ? before.length : end;
            if (last <= fold.at) {
                const at = fold.at + delta;
                return Object.assign({}, fold, {at: after.lastIndexOf("\n", at - 1) + 1, to: fold.to + delta});
            }
            // What is added after the structure, such as its copy, stays outside.
            if (edit.at > fold.to || edit.at === fold.to && !edit.removed && after[edit.at] === "\n")
                return fold;
            if (padding || edit.at >= fold.at && last <= head)
                return Object.assign({}, fold, {to: fold.to + delta});
            return null;
        }).filter(fold => fold !== null);
    }

    // Take the ends of the folds from the structures just read; one that is no longer a structure
    // opens. After a load, the folds left in this document close again. True when a fold changed.
    function follow(boxes) {
        const before = folds;
        const next = [];
        for (const fold of folds) {
            const line = editor.positionOf(fold.at)[0];
            const box = boxes.find(item => item.first === line && item.kind === fold.kind && foldable(item));
            if (box)
                next.push(endOf(box.last) === fold.to ? fold : Object.assign({}, fold, {to: endOf(box.last)}));
        }
        if (next.length !== before.length || next.some((fold, index) => fold !== before[index]))
            folds = next;
        if (restoring && available) {
            restoring = false;
            restore(boxes);
        }
        return folds !== before;
    }

    function body(box, text) {
        return editor.textBetween(editor.lineStarts[box.first - editor.startLine], endOf(box.last), text);
    }

    function stash() {
        if (!editor.doc || editor.loading || restoring)
            return;
        const first = editor.fileLine(editor.startLine);
        const last = editor.fileLine(editor.startLine + editor.lineStarts.length);
        const others = (kept[editor.doc] ?? []).filter(item => item.line < first || item.line >= last);
        kept[editor.doc] = others.concat(folds.map(fold => ({line: editor.fileLine(editor.positionOf(fold.at)[0]),
            kind: fold.kind, text: editor.textBetween(fold.at, fold.to)})));
    }

    function reset() {
        folds = [];
        chips = [];
        restoring = true;
    }

    function restore(boxes) {
        const left = (kept[editor.doc] ?? []).slice();
        if (!left.length)
            return;
        const found = [];
        const whole = field.text;
        for (const box of boxes) {
            if (!foldable(box) || folded(box))
                continue;
            const text = body(box, whole);
            const line = editor.fileLine(box.first);
            let best = -1;
            left.forEach((item, index) => {
                if (item.kind === box.kind && item.text === text
                        && (best < 0 || Math.abs(item.line - line) < Math.abs(left[best].line - line)))
                    best = index;
            });
            if (best < 0)
                continue;
            left.splice(best, 1);
            const fold = foldOf(box);
            const head = headEnd(fold);
            const inside = position => position > head && position <= fold.to;
            const selection = editor.selectionHere;
            if (!fold.error && !inside(field.cursorPosition)
                    && !(selection && selection.from[0] > box.first && selection.from[0] <= box.last))
                found.push(fold);
        }
        kept[editor.doc] = left;
        if (found.length)
            folds = folds.concat(found);
    }

    // An error that appears in hidden lines is shown.
    function diagnose() {
        const open = folds.filter(fold => !fold.error && broken(fold));
        if (!open.length)
            return;
        folds = folds.filter(fold => !open.includes(fold));
        editor.refold();
    }

    // Hide the lines, then place what stands for them.
    function apply() {
        if (!available)
            return;
        plugin.hide(covered.map(span => [span.first + 1, span.last]));
    }

    // Read the closing token from the hidden source, including its original spelling and length.
    function closingDelimiter(fold, last) {
        const tail = field.text.slice(editor.lineStarts[last], fold.to).trim();
        switch (fold.kind) {
        case "block": return /^<!--[ \t]*\/[ \t]*(?:BLOC|BLOCK)[ \t]*-->$/.test(tail) ? tail : "";
        case "front": return /^(---|\.\.\.)$/.test(tail) ? tail : "";
        case "div": return /^:{3,}$/.test(tail) ? tail : "";
        case "comment": return tail.includes("-->") ? "-->" : "";
        case "math": return tail.includes("$$") ? "$$" : "";
        case "code": {
            const opening = field.text.slice(fold.at, headEnd(fold)).match(/`{3,}|~{3,}/)?.[0];
            return opening && /^(`{3,}|~{3,})$/.test(tail)
                && tail[0] === opening[0] && tail.length >= opening.length ? tail : "";
        }
        default: return "";
        }
    }

    function place() {
        const unseen = root.hidden();
        chips = folds.filter(fold => !unseen.has(lineOf(fold.at))).map(fold => {
            const rect = field.positionToRectangle(headEnd(fold));
            const first = editor.startLine + lineOf(fold.at);
            const last = lineOf(fold.to);
            return {x: rect.x + 4, y: rect.y, height: rect.height, at: fold.at, error: fold.error,
                closing: closingDelimiter(fold, last), line: editor.fileLine(first) + 1,
                count: editor.fileLine(editor.startLine + last) - editor.fileLine(first)};
        });
    }
}
