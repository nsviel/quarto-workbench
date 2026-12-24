function selectionKey(selection) {
    return JSON.stringify(Object.keys(selection).sort().map(key => [key, selection[key]]));
}

function cachedAttachment(cache, file, selection) {
    const key = selectionKey(selection);
    return cache.find(entry => entry.file === file && entry.selection === key);
}

function rememberDocument(cache, pending, file, payload, bytes) {
    const selection = pending?.file === file ? selectionKey(pending.selection)
        : cache.find(entry => entry.file === file)?.selection ?? selectionKey({});
    const entries = [{ file, payload, bytes, selection }];
    let size = bytes;
    for (const entry of cache) {
        if (entry.file !== file && entries.length < 3 && size + entry.bytes <= 128 * 1024 * 1024) {
            entries.push(entry);
            size += entry.bytes;
        }
    }
    return entries;
}

function conversation(activeTurn, turnAt) {
    const history = [];
    for (let i = activeTurn - 1; i >= 0 && history.length < 3; --i) {
        const turn = turnAt(i);
        if (turn.reply && !turn.failed && !turn.usedContext)
            history.unshift({ user: turn.prompt.slice(0, 300), assistant: turn.reply.slice(0, 600) });
    }
    return history;
}

function retrySubmission(input) {
    const checkpoint = input.checkpoint;
    const request = checkpoint && input.request.file
        ? Object.assign({}, input.request, { file: "", retryInitialDocument: true })
        : input.request;
    return { request, cache: checkpoint?.payload || input.cache, checkpoint: null };
}

function knowledgeRequest(instruction, file, refs, allowSearch) {
    const target = refs.length === 1 && !refs[0].note.truncated ? refs[0].note : null;
    const search = allowSearch && /^(?:cherche(?:r)? (?:des |les )?notes?|search notes)\s*:\s*(.+)$/i.exec(instruction.trim());
    if (search)
        return {query: search[1], target};
    return {target, request: {
        version: 1, instruction, file: String(file),
        context: {notes: refs.map(({note}) => ({id: note.id, title: note.title,
            text: note.text.slice(0, Math.floor(3000 / refs.length))}))},
        instructions: target
            ? "If explicitly asked to edit the single referenced note, propose its complete Markdown replacement in replacement. Otherwise use an empty replacement."
            : allowSearch
                ? "Answer the question or, if it needs notes from Knowledge, return a short literal search query in searchQuery. Use an empty replacement."
                : "Answer the question. Use empty searchQuery and replacement.",
        schema: {
            type: "object",
            properties: {answer: {type: "string"}, searchQuery: {type: "string"}, replacement: {type: "string"}},
            required: ["answer", "replacement", "searchQuery"],
            additionalProperties: false
        }
    }};
}

function knowledgeResult(result, target, allowSearch) {
    if (typeof result?.answer !== "string" || result.answer.length > 12000
            || typeof result.replacement !== "string" || result.replacement.length > 16000
            || typeof result.searchQuery !== "string")
        return {error: "The provider returned an invalid answer."};
    const query = allowSearch ? result.searchQuery.trim() : "";
    if (query)
        return result.searchQuery.length <= 160 ? {query} : {error: "The provider returned an invalid note search."};
    return {answer: result.answer, replacement: target ? result.replacement : ""};
}

function markdownMatches(notes) {
    return notes.filter(note => !note.isProtected && ["code", "text"].includes(note.type)
        && ["text/markdown", "text/x-markdown", "text/x-gfm"].includes(note.mime)).slice(0, 8);
}
