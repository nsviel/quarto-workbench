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
            title: document.label, depth: 1, guides: [], last, expandable: true, open,
            node: data ? data.tree : null});
        if (!open || !data)
            return;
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
                const name = node.kind + ":" + node.title;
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
    });
    return rows;
}

// The slides of the deck a presentation renders: its title slides included, hidden ones left out.
// null while one of its documents could not be read.
function slideCount(documents, trees) {
    let count = 0;
    for (const document of documents) {
        const data = trees[document.path];
        if (!data)
            return null;
        count += slidesOf(data.tree).filter(slide => !slide.commented).length + (data.hasTitle ? 1 : 0);
    }
    return count;
}

// The rows of the Overview: those of the tree, one run per presentation. Each run starts with the
// header of its column, the document row itself when the presentation has only one.
function overview(course, presentations, documents, trees, expanded) {
    const rows = [];
    for (const presentation of presentations) {
        const own = documents.filter(document => document.root === presentation.root);
        // A column always shows its documents, whatever is folded in the tree.
        const open = Object.assign({}, expanded);
        for (const document of own)
            open[document.path] = true;
        const run = flatten(course, own, trees, open).slice(1);
        for (const row of run)
            if (row.kind === "document")
                row.expandable = false;
        const head = {column: true, root: presentation.root, heading: presentation.label,
            slides: slideCount(own, trees)};
        if (own.length > 1)
            rows.push(Object.assign({key: "presentation:" + presentation.root, doc: "", id: "",
                kind: "presentation", title: presentation.label, depth: 0, guides: [], last: true,
                expandable: false, open: true, node: null}, head));
        else
            Object.assign(run[0], head);
        rows.push(...run);
    }
    return rows;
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
