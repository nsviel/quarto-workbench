.pragma library

function walk(node, visit) {
    visit(node);
    for (const child of node.children)
        walk(child, visit);
}

function find(tree, id) {
    let found = null;
    walk(tree, node => { if (node.id === id) found = node; });
    return found;
}

// Innermost node that starts on the given line, else the innermost containing it.
function atLine(tree, line) {
    let exact = null;
    let containing = null;
    walk(tree, node => {
        if (node.kind === "document")
            return;
        if (node.start === line)
            exact = node;
        if (node.start <= line && line < node.end)
            containing = node;
    });
    return exact || containing;
}

function slidesOf(node) {
    const result = [];
    walk(node, item => { if (item.kind === "slide") result.push(item); });
    return result;
}

// The part of a slide written on this line: the last range around it, parts going inwards.
function partAt(node, line) {
    let found = -1;
    (node.parts ?? []).forEach((part, index) => {
        if (part.start <= line && line < part.end)
            found = index;
    });
    return found;
}

function label(node) {
    if (node.kind === "block")
        return node.title || "Block";
    if (node.name)
        return node.name;
    if (node.quiz)
        return "Quiz · " + node.title;
    return node.title || node.excerpt || "Untitled";
}

// The title the source gives a slide or a section, "" without one: nothing is made up from content.
function authored(node) {
    return node.name || (node.quiz && node.title ? "Quiz · " + node.title : node.title);
}

// The place of each slide of a presentation in its source, by id: the title slide first when there is
// one, hidden slides counted, a quiz once. Nothing of a render takes part.
function numbers(data) {
    const result = data.hasTitle ? {title: 1} : {};
    let number = data.hasTitle ? 1 : 0;
    for (const slide of slidesOf(data.tree))
        result[slide.id] = ++number;
    return result;
}

// What a presentation is called: the title it gives itself, else where it lies.
function title(presentation, trees) {
    return presentation ? trees[presentation.path]?.title || presentation.label : "";
}

// Rows of the tree view. A container key survives edits that renumber node ids.
function flatten(course, documents, trees, expanded) {
    const rows = [];
    if (!course)
        return rows;
    rows.push({key: course.path, doc: "", id: "", kind: "course", title: course.name, depth: 0,
        guides: [], last: true, expandable: false, open: true, node: null});
    documents.forEach((document, index) => {
        const data = trees[document.path];
        const open = expanded[document.path] === true;
        const last = index === documents.length - 1;
        rows.push({key: document.path, doc: document.path, id: "doc", kind: "document",
            title: title(document, trees), depth: 1, guides: [], last, expandable: true, open,
            node: data ? data.tree : null});
        if (!open || !data)
            return;
        const start = rows.length;
        // A slide rendering to several ones unfolds into them. They are views of it: they carry its
        // id, so that whatever is done to one is done to the whole.
        const addParts = (row, expandedByDefault) => {
            const parts = row.node?.parts ?? [];
            if (row.kind === "slide" && parts.length)
                Object.assign(row, {expandable: true, open: expanded[row.key] === true});
            rows.push(row);
            if (row.kind !== "slide" || !row.open)
                return;
            parts.forEach((part, index) => rows.push({key: row.key + "/" + index, doc: row.doc,
                id: row.id, kind: "part", part: index, title: part.label, depth: row.depth + 1,
                guides: row.guides.concat([!row.last]), last: index === parts.length - 1,
                expandable: false, open: false, node: row.node, slide: row.node}));
        };
        const visit = (children, parentKey, depth, guides) => {
            const seen = {};
            children.forEach((node, position) => {
                const lastChild = position === children.length - 1;
                // A block is not told by its title, which may change or be missing: by what it opens on.
                const name = node.kind + ":" + (node.kind === "block" ? slidesOf(node)[0]?.title ?? "" : node.title);
                seen[name] = (seen[name] || 0) + 1;
                const key = parentKey + "/" + name + "#" + seen[name];
                // A level-1 heading is shown once: its title slide is the section row itself.
                const slide = node.kind === "section" ? node.children[0] : null;
                const nested = node.kind === "section" ? node.children.slice(1) : node.children;
                const expandable = nested.length > 0;
                const isOpen = expanded[key] !== false;
                addParts({key, doc: document.path, id: node.id, kind: node.kind, title: label(node),
                    untitled: node.kind === "slide" && !node.title && !node.name, depth, guides, last: lastChild,
                    expandable, open: isOpen, node, slide: node.kind === "slide" ? node : slide});
                if (expandable && isOpen)
                    visit(nested, key, depth + 1, guides.concat([!lastChild]));
            });
        };
        // The opening slide reads as a block of its own. Only the tree shows it: a comment before
        // the first slide would add an empty one to the deck.
        const first = data.tree.children[0];
        const cover = data.hasTitle
            ? {id: "title", kind: "title", title: "Title slide", node: null, slide: {hash: "title"}}
            : first?.kind === "slide"
                ? {id: first.id, kind: "slide", title: label(first), untitled: !first.title && !first.name, node: first,
                    slide: first}
                : null;
        const rest = data.tree.children.slice(cover && !data.hasTitle ? 1 : 0);
        if (cover) {
            const key = document.path + "/cover";
            const coverLast = rest.length === 0;
            const isOpen = expanded[key] !== false;
            rows.push({key, doc: document.path, id: "cover", target: cover.id, kind: "cover",
                title: "Cover", depth: 2, guides: [!last], last: coverLast, expandable: true,
                open: isOpen, node: null, slide: null});
            if (isOpen)
                addParts(Object.assign({key: key + "/slide", doc: document.path, depth: 3,
                    guides: [!last, !coverLast], last: true, expandable: false, open: false}, cover));
        }
        visit(rest, document.path, 2, [!last]);
        // A part is a view of its slide, which alone is numbered.
        const numbered = numbers(data);
        for (let i = start; i < rows.length; ++i) {
            if (rows[i].slide && rows[i].kind !== "part")
                rows[i].number = numbered[rows[i].slide.id ?? "title"];
        }
    });
    enclose(rows);
    return rows;
}

// Every row of an open block, its header included, is given the blocks around it: `areas`, the outer
// one first, with whether the row begins or ends each. For the drawing alone.
function enclose(rows) {
    rows.forEach((head, start) => {
        if (head.kind !== "block" || !head.open)
            return;
        let end = start;
        while (rows[end + 1]?.doc === head.doc && rows[end + 1].depth > head.depth)
            end++;
        for (let i = start; i <= end; ++i)
            (rows[i].areas || (rows[i].areas = [])).push({depth: head.depth, top: i === start, bottom: i === end});
    });
}

// --- Indicators -----------------------------------------------------------------------------------

// Source slides under a node, as shown to an audience or hidden (commented out, or by Reveal).
function counts(node) {
    const slides = slidesOf(node);
    const hidden = slides.filter(slide => slide.hidden).length;
    return {count: slides.length - hidden, hidden};
}

// What a presentation holds, its title slide included: {visible, hidden, quizzes}, the quizzes being
// those shown. null while it could not be read. Kept on the tree it is read from, which is replaced
// whenever that presentation changes: the others are not counted again.
function stats(presentation, trees) {
    const data = trees[presentation.path];
    if (!data)
        return null;
    if (!data.stats) {
        const found = counts(data.tree);
        data.stats = {visible: found.count + (data.hasTitle ? 1 : 0), hidden: found.hidden,
            quizzes: slidesOf(data.tree).filter(slide => slide.quiz && !slide.hidden).length};
    }
    return data.stats;
}

// The sums over a project; `largest` is what its biggest presentation shows.
function totals(presentations, trees) {
    const result = {presentations: presentations.length, visible: 0, hidden: 0, largest: 0};
    for (const presentation of presentations) {
        const found = stats(presentation, trees);
        if (!found)
            continue;
        result.visible += found.visible;
        result.hidden += found.hidden;
        result.largest = Math.max(result.largest, found.visible);
    }
    return result;
}

function plural(number, one, many) {
    return number + " " + (number === 1 ? one : many ?? one + "s");
}

// A bare number of slides counts those shown; hidden ones are always named.
function slidesText(visible, hidden) {
    return hidden ? visible + " visible · " + hidden + " hidden" : plural(visible, "slide");
}

// The indicator at the end of a row.
function rowCount(row) {
    const hidden = row?.hidden ? row.hidden + " hidden" : "";
    return row?.count === undefined ? hidden : row.count + (hidden ? " · " + hidden : "");
}

// The rows of the Overview: those of the tree, one run per presentation. Each run starts with the
// document row, the header of its column.
function overview(course, presentations, trees, expanded) {
    const rows = [];
    for (const presentation of presentations) {
        // A column always shows its document, whatever is folded in the tree.
        const open = Object.assign({}, expanded, {[presentation.path]: true});
        const run = flatten(course, [presentation], trees, open).slice(1);
        const found = stats(presentation, trees);
        Object.assign(run[0], {expandable: false, column: true, heading: run[0].title,
            detail: presentation.label, slides: found?.visible ?? null, hiddenSlides: found?.hidden ?? 0,
            quizzes: found?.quizzes ?? 0});
        const data = trees[presentation.path];
        for (const row of run) {
            if (row.kind === "section" || row.kind === "block")
                Object.assign(row, counts(row.node));
            else if (row.kind === "cover") {
                const hidden = !data.hasTitle && data.tree.children[0].hidden ? 1 : 0;
                Object.assign(row, {count: 1 - hidden, hidden});
            }
        }
        rows.push(...run);
    }
    return rows;
}

// The three ways Overview shows the presentations.
const MODES = ["structure", "blocks", "thumbnails"];

// The rows of the Blocks mode: the blocks of each presentation with what they count, and what lies
// outside them - cover, sections, and loose slides in a row gathered in one "run" row. Each is closed
// unless `opened` holds its key; a null `opened` opens them all. A block row carries its rank among
// the blocks of its presentation, which the rows inside it share.
function plan(course, presentations, trees, opened) {
    const rows = [];
    const isOpen = key => opened === null || opened[key] === true;
    for (const presentation of presentations) {
        const run = overview(course, [presentation], trees, {});
        const quizzes = run[0].quizzes;
        run[0].summary = quizzes ? plural(quizzes, "quiz", "quizzes") : "";
        rows.push(run[0]);
        let closed = -1;        // the depth under which rows are left out
        let blocks = 0;
        const around = [];      // the blocks being listed: {depth, tint}
        for (let i = 1; i < run.length; ++i) {
            const row = run[i];
            while (around.length && row.depth <= around[around.length - 1].depth)
                around.pop();
            // Counted whether shown or not, so that a block keeps its colour.
            const tint = row.kind === "block" ? blocks++ : around[around.length - 1]?.tint;
            if (row.kind === "block")
                around.push({depth: row.depth, tint});
            if (closed >= 0 && row.depth > closed)
                continue;
            closed = -1;
            row.tint = tint;
            let end = i;
            while (row.depth === 2 && row.kind === "slide" && run[end + 1]?.depth === 2
                    && run[end + 1].kind === "slide")
                end++;
            if (end > i) {
                const slides = run.slice(i, end + 1);
                const key = presentation.path + "/run/" + row.key;
                const open = isOpen(key);
                const last = slides[slides.length - 1].last;
                rows.push({key, doc: row.doc, id: "run:" + row.id, kind: "run", ids: slides.map(item => item.id),
                    hidden: slides.filter(item => item.node.hidden).length,
                    title: slides.length + " slides", depth: 2, guides: row.guides, last, local: true,
                    expandable: true, open, node: null, slide: null});
                if (open)
                    slides.forEach((item, at) => rows.push(Object.assign({}, item, {depth: 3,
                        guides: row.guides.concat([!last]), last: at === slides.length - 1})));
                i = end;
                continue;
            }
            if (["cover", "section", "block"].includes(row.kind)) {
                const open = row.expandable && isOpen(row.key);
                rows.push(Object.assign(row, {local: true, open}));
                if (!open)
                    closed = row.depth;
            } else {
                rows.push(row);
            }
        }
    }
    return rows;
}

// The rows of the Thumbnails mode: each presentation and, after it, its slides in source order, those
// of a block under the row of that block, open unless `closed` holds its key. A slide opening a section
// is the row of that section, as in the tree. `within` is the innermost block of a row, `blocks` the
// keys of all those around it.
function sheet(course, presentations, trees, closed) {
    const rows = [];
    for (const presentation of presentations) {
        // Whatever is folded in the tree, every slide is there.
        const run = overview(course, [presentation], trees, {[presentation.path]: true});
        rows.push(run[0]);
        const around = [];      // the blocks being listed: {depth, key, tint, open}
        let blocks = 0;
        for (const row of run.slice(1)) {
            while (around.length && row.depth <= around[around.length - 1].depth)
                around.pop();
            const tint = row.kind === "block" ? blocks++ : around[around.length - 1]?.tint;
            const shown = around.every(block => block.open);
            Object.assign(row, {tint, within: around[around.length - 1]?.key ?? "",
                blocks: around.map(block => block.key)});
            if (row.kind === "block") {
                const open = closed[row.key] !== true;
                if (shown)
                    rows.push(Object.assign(row, {group: true, local: true, expandable: true, open}));
                around.push({depth: row.depth, key: row.key, tint, open});
            } else if (shown && row.slide && !["cover", "part"].includes(row.kind)) {
                rows.push(row);
            }
        }
    }
    return rows;
}

// The keys to open in the Blocks mode so that these nodes of a presentation show.
function revealing(course, presentation, trees, ids) {
    const rows = plan(course, [presentation], trees, null);
    const keys = [];
    for (const id of ids) {
        let at = rows.findIndex(row => row.kind !== "run" && (row.id === id || row.kind === "cover" && row.target === id));
        if (at < 0)
            continue;
        let depth = rows[at].depth;
        while (--at >= 0) {
            if (rows[at].depth < depth) {
                depth = rows[at].depth;
                if (rows[at].local)
                    keys.push(rows[at].key);
            }
        }
    }
    return keys;
}

// What each presentation is called in a selector: its title without the name of the project, which is
// shown beside it, else its label when two would read alike.
function shortNames(presentations, trees, project) {
    const name = project.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const short = presentations.map(presentation => {
        const full = trees[presentation.path]?.pagetitle || title(presentation, trees);
        if (!name)
            return full;
        return full.replace(new RegExp("^" + name + "\\s*[-–—:|·]\\s*", "i"), "")
            .replace(new RegExp("\\s*[-–—:|·]\\s*" + name + "$", "i"), "");
    });
    const result = {};
    presentations.forEach((presentation, index) => result[presentation.path]
        = short.indexOf(short[index]) === short.lastIndexOf(short[index]) && short[index]
            ? short[index] : presentation.label);
    return result;
}

// The blocks with a description that lines [start, end) lie in or hold, when the lines do not already
// carry it: what the assistant is told beside them.
function describedAround(tree, start, end) {
    const result = [];
    walk(tree, node => {
        if (node.kind === "block" && node.description && node.start < start && node.end > start)
            result.push({title: node.title, description: node.description});
    });
    return result;
}

// What folds inside the documents: cover, sections and blocks, at any depth.
function branches(course, documents, trees) {
    const open = {};
    for (const document of documents)
        open[document.path] = true;
    return flatten(course, documents, trees, open)
        .filter(row => row.expandable && !["document", "slide"].includes(row.kind)).map(row => row.key);
}

// Lines shown by the editor for a selection: the neighbouring range, or the primary node alone.
function editorRange(data, ids, primary) {
    if (!data)
        return null;
    if (primary === "doc")
        return {start: 0, end: data.lineCount};
    const nodes = ids.map(id => find(data.tree, id)).filter(node => node && node.kind !== "document")
        .sort((a, b) => a.start - b.start);
    if (!nodes.length)
        return null;
    let contiguous = true;
    for (let i = 1; i < nodes.length; ++i)
        contiguous = contiguous && nodes[i].start <= nodes[i - 1].end;
    if (contiguous)
        return {start: nodes[0].start, end: Math.max(...nodes.map(node => node.textEnd))};
    const node = find(data.tree, primary) || nodes[0];
    return {start: node.start, end: node.textEnd};
}

// Line diff for the review of an assistant proposal: [{mark: " " | "-" | "+", text}].
function diff(before, after) {
    const a = before.replace(/\n$/, "").split("\n");
    const b = after.replace(/\n$/, "").split("\n");
    if (a.length * b.length > 4000000)
        return a.map(text => ({mark: "-", text})).concat(b.map(text => ({mark: "+", text})));
    const table = [];
    for (let i = a.length; i >= 0; --i) {
        table[i] = new Array(b.length + 1).fill(0);
        for (let j = b.length - 1; i < a.length && j >= 0; --j)
            table[i][j] = a[i] === b[j] ? table[i + 1][j + 1] + 1 : Math.max(table[i + 1][j], table[i][j + 1]);
    }
    const result = [];
    let i = 0;
    let j = 0;
    while (i < a.length || j < b.length) {
        if (i < a.length && j < b.length && a[i] === b[j]) {
            result.push({mark: " ", text: a[i]});
            ++i;
            ++j;
        } else if (i < a.length && (j === b.length || table[i + 1][j] >= table[i][j + 1])) {
            result.push({mark: "-", text: a[i++]});
        } else {
            result.push({mark: "+", text: b[j++]});
        }
    }
    return result;
}

// --- Timeline -------------------------------------------------------------------------------------

// The tracks of the Timeline, from the rows of `sheet` with every block open: for each presentation
// the row of each slide at its place in the source (`cells`, from 0), its blocks and the runs of
// slides in no block, all as places [from, to).
function tracks(rows) {
    const result = [];
    let track = null;
    let waiting = [];       // blocks still without a slide: they stand where the next one is
    const settle = at => {
        for (const block of waiting)
            block.from = block.to = at;
        waiting = [];
    };
    rows.forEach((row, index) => {
        if (row.column) {
            if (track)
                settle(track.cells.length);
            track = {doc: row.doc, head: index, cells: [], blocks: [], loose: [], levels: 0};
            result.push(track);
        } else if (row.group) {
            const block = {index, level: row.blocks.length, from: -1, to: -1};
            track.blocks.push(block);
            track.levels = Math.max(track.levels, block.level + 1);
            waiting.push(block);
        } else {
            const at = row.number - 1;
            track.cells[at] = index;
            const around = row.blocks;
            for (const block of track.blocks) {
                if (!around.includes(rows[block.index].key))
                    continue;
                if (block.from < 0)
                    block.from = at;
                block.to = at + 1;
            }
            waiting = waiting.filter(block => block.from < 0);
            // A block that was passed without a slide is placed before this one.
            for (const block of waiting.filter(block => !around.includes(rows[block.index].key)))
                block.from = block.to = at;
            waiting = waiting.filter(block => block.from < 0);
            const run = track.loose[track.loose.length - 1];
            if (around.length)
                return;
            if (run && run.to === at)
                run.to++;
            else
                track.loose.push({from: at, to: at + 1});
        }
    });
    if (track)
        settle(track.cells.length);
    return result;
}

// The slides between two marks of the ruler, for marks at least `room` pixels apart.
function rulerStep(unit, room) {
    return [1, 2, 5, 10, 20, 50, 100, 200, 500].find(step => step * unit >= room) ?? 1000;
}

// --- Structural editing ---------------------------------------------------------------------------

// What tells a node from the others whatever its id becomes: ids are positions.
function mark(node) {
    return node.kind === "slide" ? "slide:" + node.hash
        : node.kind + ":" + (node.kind === "block" ? "" : node.title) + "[" + node.children.map(mark).join(",") + "]";
}

// The ids and kinds in order: unchanged, every id still names the node it named.
function shape(tree) {
    const parts = [];
    walk(tree, node => parts.push(node.id + node.kind));
    return parts.join(" ");
}

// The ids, in `tree`, of the nodes marked so; a mark given twice takes two nodes.
function marked(tree, marks) {
    const wanted = marks.slice();
    const result = [];
    walk(tree, node => {
        const at = node.kind === "document" ? -1 : wanted.indexOf(mark(node));
        if (at >= 0) {
            wanted.splice(at, 1);
            result.push(node.id);
        }
    });
    return result;
}

// The ids of `before`, as they are in `after`. The document and the title slide keep theirs.
function remap(before, after, ids) {
    const nodes = ids.map(id => find(before, id)).filter(node => node && node.kind !== "document");
    return ids.filter(id => id === "doc" || id === "title").concat(marked(after, nodes.map(mark)));
}

// The selected nodes that no other selected node contains, in source order.
function outermost(tree, ids) {
    const chosen = new Set(ids);
    const result = [];
    const visit = node => {
        if (node.kind !== "document" && chosen.has(node.id))
            result.push(node);
        else
            node.children.forEach(visit);
    };
    visit(tree);
    return result;
}

// What a selected section or block carries along: id -> true.
function covered(tree, ids) {
    const result = {};
    if (tree) {
        for (const node of outermost(tree, ids))
            walk(node, item => {
                if (item !== node)
                    result[item.id] = true;
            });
    }
    return result;
}

// The line a drop inserts before, as `target_line` of qmd.py.
function insertLine(tree, node, where) {
    if (!node || node.kind === "document")
        return tree.end;
    if (where === "before")
        return node.start;
    return where === "inside" && node.kind === "block" ? node.close ?? node.end : node.end;
}

// Why `dragged` cannot go before line `position` of `tree`: "" when it can, null when dropping there
// would change nothing. The backend checks again: this is what the pointer is told meanwhile.
function dropProblem(tree, dragged, same, position, copy) {
    if (same) {
        if (dragged.some(node => node.start < position && position < node.end))
            return "A branch cannot go into itself";
        if (!copy && dragged.length === 1 && (position === dragged[0].start || position === dragged[0].end))
            return null;
    }
    // A section takes the slides that follow it; a block ends the section around it.
    const last = dragged[dragged.length - 1];
    const block = dragged.some(node => node.kind === "block");
    if (last.kind !== "section" && !block)
        return "";
    const moved = new Set();
    if (same && !copy)
        dragged.forEach(node => walk(node, item => moved.add(item.id)));
    let next = null;
    let parent = null;
    const closes = [];
    const visit = (node, around) => {
        if (node.kind === "block" && node.close !== null)
            closes.push(node.close);
        if (!next && node.kind !== "document" && node.start >= position && !moved.has(node.id)) {
            next = node;
            parent = around;
        }
        node.children.forEach(child => visit(child, node));
    };
    visit(tree, null);
    // Only a loose slide with no block closing before it would be taken along.
    if (!next || next.kind !== "slide" || closes.some(line => line >= position && line < next.start))
        return "";
    if (last.kind === "section" || parent?.kind === "section")
        return "The slides that follow would change section";
    return "";
}

// id -> fold key, as the rows of the tree name them, whatever is folded now.
function foldKeys(course, path, trees) {
    const result = {};
    for (const row of flatten(course, [{path, label: ""}], trees, {[path]: true})) {
        if (row.expandable && ["section", "block"].includes(row.kind))
            result[row.id] = row.key;
    }
    return result;
}

// The ids around `id`, outermost first.
function ancestors(tree, id) {
    const visit = (node, path) => {
        if (node.id === id)
            return path;
        for (const child of node.children) {
            const found = visit(child, path.concat([node.id]));
            if (found)
                return found;
        }
        return null;
    };
    return visit(tree, []) ?? [];
}
