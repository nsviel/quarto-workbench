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
