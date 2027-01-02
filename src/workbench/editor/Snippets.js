.pragma library
// Snippets of snippets.json: a prefix expands on Tab, then Tab goes from field to field.
// In a body, ${1:default} and $1 are fields, visited in order and ending at $0 (else at the end);
// a number used twice is one field written in two places; \$ is a dollar.

const word = /[A-Za-z0-9_\u00c0-\u024f]/;

// Longest prefixes first, so that "->" wins over "-" and "/BLOC" over "BLOC".
function parse(text) {
    return Object.values(JSON.parse(text)).map(item => Object.assign(item, {body: [].concat(item.body)}))
        .sort((a, b) => b.prefix.length - a.prefix.length);
}

// Put block delimiters on their own lines. The selection goes in the first field as literal text.
function structure(snippet, text, from, to, selected) {
    const lineStart = from ? text.lastIndexOf("\n", from - 1) + 1 : 0;
    const before = text.slice(lineStart, from);
    const indent = /^[ \t]*/.exec(text.slice(lineStart))[0];
    const previousStart = lineStart > 1 ? text.lastIndexOf("\n", lineStart - 2) + 1 : 0;
    const previous = text.slice(previousStart, Math.max(0, lineStart - 1));
    const prefix = before.trim() ? "\n\n" + indent
        : previous.trim() ? "\n" + indent : indent.slice(before.length);
    const suffix = to < text.length && text[to] !== "\n" ? "\n\n" + indent : "";
    const marker = snippet.body[0][0];
    // Keep an enclosing fence longer than fences of the same kind in its contents.
    const runs = new RegExp("^[ \\t]*(" + marker + "{3,})", "gm");
    let longest = 0;
    let run;
    while ((run = runs.exec(selected)))
        longest = Math.max(longest, run[1].length);
    const extra = Math.max(0, longest - 2);
    const body = snippet.body.map(line => line.startsWith(marker) ? marker.repeat(extra) + line : line);
    const result = expand(body, indent);
    const at = result.stops[0].ranges[0][0];
    // The template already supplies the indentation of the first line of the field.
    if (before.length < indent.length)
        selected = selected.slice(indent.length - before.length);
    result.text = prefix + result.text.slice(0, at) + selected + result.text.slice(at) + suffix;
    const shift = prefix.length + selected.length;
    for (const stop of result.stops)
        stop.ranges = stop.ranges.map(([start, end]) => [start + shift, end + shift]);
    return result;
}

// The snippet whose prefix ends `before`, the line up to the cursor. A word prefix must not end a
// longer word, a symbol must stand alone.
function find(snippets, before, after) {
    if (after && word.test(after))
        return null;
    return snippets.find(item => {
        if (!before.endsWith(item.prefix))
            return false;
        const previous = before.charAt(before.length - item.prefix.length - 1);
        return !previous || (word.test(item.prefix.charAt(0)) ? !word.test(previous) : /\s/.test(previous));
    }) ?? null;
}

// {text, stops}: the text at this indentation, and the fields in the order they are visited.
function expand(body, indent) {
    const source = body.map((line, index) => index && line !== "" ? indent + line : line).join("\n");
    const pattern = /\\\$|\$(\d+)|\$\{(\d+)(?::([^}]*))?\}/g;
    const defaults = {};
    let match;
    while ((match = pattern.exec(source)))
        if (match[3])
            defaults[match[2]] = match[3];
    const fields = {};
    let text = "";
    let done = 0;
    while ((match = pattern.exec(source))) {
        text += source.slice(done, match.index);
        done = pattern.lastIndex;
        const number = match[1] ?? match[2];
        if (number === undefined) {
            text += "$";
            continue;
        }
        const value = defaults[number] ?? "";
        fields[number] = fields[number] ?? [];
        fields[number].push([text.length, text.length + value.length]);
        text += value;
    }
    text += source.slice(done);
    const stops = Object.keys(fields).map(Number).filter(number => number > 0).sort((a, b) => a - b)
        .map(number => ({ranges: fields[number], placeholder: !!defaults[number]}));
    stops.push({ranges: fields[0] ?? [[text.length, text.length]], placeholder: false});
    return {text, stops};
}

// What changed between two texts; the cursor, just after what was typed, settles repeated letters.
function change(before, after, cursor) {
    const delta = after.length - before.length;
    const removed = Math.max(0, -delta);
    const inserted = Math.max(0, delta);
    const at = cursor - inserted;
    if (delta && at >= 0 && before.slice(0, at) === after.slice(0, at)
            && before.slice(at + removed) === after.slice(at + inserted))
        return {at, removed, inserted};
    const shortest = Math.min(before.length, after.length);
    let head = 0;
    while (head < shortest && before[head] === after[head])
        ++head;
    let tail = 0;
    while (tail < shortest - head && before[before.length - 1 - tail] === after[after.length - 1 - tail])
        ++tail;
    return {at: head, removed: before.length - head - tail, inserted: after.length - head - tail};
}

// Where a range is after a change. The field being filled also grows from its two ends.
function moved(range, edit, filling) {
    const [start, end] = range;
    const delta = edit.inserted - edit.removed;
    const last = edit.at + edit.removed;
    if (filling && edit.at >= start && last <= end)
        return [start, end + delta];
    if (last <= start)
        return [start + delta, end + delta];
    if (edit.at >= end)
        return range;
    return [Math.min(start, edit.at), Math.max(edit.at + edit.inserted, end + delta)];
}
