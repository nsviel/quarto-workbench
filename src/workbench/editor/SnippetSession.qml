import QtQuick
import Quickshell
import Quickshell.Io
import "Snippets.js" as Snippets

// The snippets of the editor and the fields of the one being filled. The editor feeds it every
// change and cursor move.
Item {
    id: root

    required property var field         // the TextEdit
    property var snippets: []
    readonly property var structures: snippets.filter(item => item.structure)
        .sort((a, b) => a.structure - b.structure)
    property var stops: []              // the fields still to fill, while there are several
    property int index: 0
    property string seen: ""
    readonly property bool active: stops.length > 0
    signal expanding()                  // the text is about to be replaced by a snippet

    FileView {
        path: Quickshell.shellPath("src/workbench/editor/snippets.json")
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                root.snippets = Snippets.parse(text());
            } catch (error) {
                console.warn("snippets.json: " + error);
            }
        }
    }

    function end() {
        stops = [];
        index = 0;
    }

    // Tab: expand what was just typed, else go to the next field. False leaves Tab its usual job.
    // A field with a default, such as a width, only moves on: what is typed there is a value.
    function tab() {
        if (active && stops[index].placeholder)
            return next();
        return expand() || next();
    }

    function expand() {
        const at = field.cursorPosition;
        if (field.selectionStart !== field.selectionEnd)
            return false;
        const all = field.text;
        const before = all.slice(all.lastIndexOf("\n", at - 1) + 1, at);
        const snippet = Snippets.find(snippets, at ? before : "", all.charAt(at));
        if (!snippet)
            return false;
        const result = Snippets.expand(snippet.body, /^[ \t]*/.exec(before)[0]);
        const from = at - snippet.prefix.length;
        apply(result, from, at);
        return true;
    }

    function apply(result, from, to, replace) {
        // A snippet inside a field comes before the fields that were still to fill.
        const rest = stops.slice(index + 1);
        stops = rest;
        index = -1;
        expanding();
        if (!replace?.(from, result.text)) {
            field.remove(from, to);
            field.insert(from, result.text);
        }
        const added = result.stops.map(stop => ({placeholder: stop.placeholder,
            ranges: stop.ranges.map(range => [from + range[0], from + range[1]])}));
        stops = added.concat(rest);
        show(0);
    }

    function next() {
        if (!active)
            return false;
        show(index + 1);
        return true;
    }

    function previous() {
        if (!active || index === 0)
            return false;
        show(index - 1);
        return true;
    }

    function show(number) {
        index = number;
        const range = stops[number].ranges[0];
        if (range[0] === range[1]) {
            field.deselect();
            field.cursorPosition = range[0];
        } else {
            field.select(range[0], range[1]);
        }
        if (number === stops.length - 1)
            end();
    }

    function textChanged() {
        const text = field.text;
        if (active) {
            const edit = Snippets.change(seen, text, field.cursorPosition);
            stops.forEach((stop, number) => stop.ranges = stop.ranges.map((range, place) =>
                Snippets.moved(range, edit, number === index && place === 0)));
            if (stops[index]?.ranges.length > 1)
                Qt.callLater(mirror);
        }
        seen = text;
    }

    // Copy what was typed to the other places of the field.
    function mirror() {
        const stop = stops[index];
        if (!stop)
            return;
        const value = field.getText(stop.ranges[0][0], stop.ranges[0][1]);
        for (let place = 1; place < stop.ranges.length; ++place) {
            const [start, end] = stop.ranges[place];
            if (field.getText(start, end) === value)
                continue;
            field.remove(start, end);
            field.insert(start, value);
            stop.ranges[place] = [start, start + value.length];
        }
    }

    // Leaving the field by hand ends the filling.
    function cursorMoved() {
        if (active)
            Qt.callLater(check);
    }

    function check() {
        const range = stops[index]?.ranges[0];
        if (range && (field.cursorPosition < range[0] || field.cursorPosition > range[1]))
            end();
    }
}
