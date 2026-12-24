.pragma library

// Room to write after each slide: blank lines shown in the editor and written only once used.
// A gap is the run of blank lines before the line that ends a slide: {at (offset of that line in
// the buffer, -1 for its end), keep (blank lines the file has there), after (the line before them),
// apart (a slide added to must stay apart from what follows)}.

const ROOM = 3;

// The offset where each line starts: found once, for any number of gaps.
function starts(lines) {
    const result = [];
    let at = 0;
    for (const line of lines) {
        result.push(at);
        at += line.length + 1;
    }
    return result;
}

function lineAt(offsets, gap) {
    if (gap.at < 0)
        return offsets.length;
    let low = 0;
    let high = offsets.length - 1;
    while (low < high) {
        const middle = Math.ceil((low + high) / 2);
        if (offsets[middle] <= gap.at)
            low = middle;
        else
            high = middle - 1;
    }
    return low;
}

// The blank lines [from, to) of a gap.
function run(lines, to) {
    let from = to;
    while (from > 0 && lines[from - 1].trim() === "")
        from--;
    return {from, to};
}

// The gaps of a freshly loaded buffer, from the backend's {line, apart} (line of the buffer).
function load(text, found) {
    const lines = text.split("\n");
    const offsets = starts(lines);
    return found.map(item => {
        const at = item.line >= lines.length ? -1 : offsets[item.line];
        const blank = run(lines, Math.min(item.line, lines.length));
        return {at, keep: blank.to - blank.from, after: lines[blank.from - 1] ?? "", apart: item.apart};
    });
}

// Indexes of the lines of the buffer the file does not have, in order.
function virtual(text, gaps) {
    const lines = text.split("\n");
    const offsets = starts(lines);
    const found = new Set();
    for (const gap of gaps) {
        const {from, to} = run(lines, lineAt(offsets, gap));
        const added = from > 0 && lines[from - 1] !== gap.after;
        const need = added && gap.apart ? Math.max(1, gap.keep) : gap.keep;
        for (let line = from + need; line < to; ++line)
            found.add(line);
    }
    return Array.from(found).sort((a, b) => a - b);
}

// What the file is to hold.
function strip(text, gaps) {
    const drop = new Set(virtual(text, gaps));
    return text.split("\n").filter((line, index) => !drop.has(index)).join("\n");
}

// Where lines must be added for every slide to have its room: [{at, count}], last first.
function missing(text, gaps) {
    const lines = text.split("\n");
    const offsets = starts(lines);
    return gaps.map(gap => {
        const {from, to} = run(lines, lineAt(offsets, gap));
        // An empty buffer already is a line to write on.
        return {at: gap.at < 0 ? text.length : gap.at, count: from > 0 ? ROOM - (to - from) : 0};
    }).filter(item => item.count > 0).sort((a, b) => b.at - a.at);
}

// A loaded buffer with its room already in: one text to give the editor, not one insert per slide.
function pad(text, gaps) {
    for (const item of missing(text, gaps)) {
        text = text.slice(0, item.at) + "\n".repeat(item.count) + text.slice(item.at);
        gaps = gaps.map(gap => gap.at >= item.at ? Object.assign({}, gap, {at: gap.at + item.count}) : gap);
    }
    return {text, gaps};
}

// The gaps after a change {at, removed, inserted} giving `text`. One whose line is gone is dropped.
function moved(text, gaps, edit) {
    const last = edit.at + edit.removed;
    return gaps.map(gap => {
        // Lines added right before its line push it; a change from there on leaves it.
        if (gap.at < 0 || edit.at > gap.at || edit.at === gap.at && edit.removed > 0)
            return gap;
        if (last > gap.at)
            return null;
        const at = gap.at + edit.inserted - edit.removed;
        return Object.assign({}, gap, {at: text.lastIndexOf("\n", at - 1) + 1});
    }).filter(gap => gap !== null);
}
