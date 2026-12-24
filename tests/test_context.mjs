import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

const context = {};
runInNewContext(readFileSync(new URL(
    "../src/core/ai/AssistantContext.js", import.meta.url), "utf8"), context);

const file = "file:///schedule.pdf";
const selection = { firstPage: 1, lastPage: 3 };
let cache = context.rememberDocument([], { file, selection }, file, "checkpoint", 128 * 1024 * 1024);
assert.equal(context.cachedAttachment(cache, file, { lastPage: 3, firstPage: 1 }).payload, "checkpoint");
assert.equal(context.cachedAttachment(cache, file, { firstPage: 1, lastPage: 2 }), undefined);
cache = context.rememberDocument(cache, null, "other", "other-checkpoint", 1);
assert.equal(cache.length, 1);
for (const name of ["b", "c", "d"])
    cache = context.rememberDocument(cache, null, name, name, 1);
assert.equal(cache.length, 3);

const turns = [
    { prompt: "old", reply: "old" },
    { prompt: "context", reply: "context", usedContext: true },
    { prompt: "failed", reply: "failed", failed: true },
    { prompt: "p".repeat(301), reply: "r".repeat(601) },
    { prompt: "latest", reply: "latest" },
];
const history = context.conversation(turns.length, index => turns[index]);
assert.equal(history.length, 3);
assert.equal(history[0].user, "old");
assert.equal(history[1].user.length, 300);
assert.equal(history[1].assistant.length, 600);
assert.equal(history[2].user, "latest");

const submission = { request: { file, document: selection }, cache: "old", checkpoint: { payload: "new" } };
const retry = context.retrySubmission(submission);
assert.equal(retry.request.file, "");
assert.equal(retry.request.retryInitialDocument, true);
assert.equal(retry.request.document, selection);
assert.equal(retry.cache, "new");
assert.equal(submission.request.file, file);
assert.equal(context.retrySubmission({ ...submission, checkpoint: null }).request, submission.request);

assert.equal(context.knowledgeRequest("Cherche des notes : agenda", "", [], true).query, "agenda");
const note = { id: "n1", text: "Content", title: "Test", truncated: true };
const knowledge = context.knowledgeRequest("Edit", "", [{note}], false);
assert.equal(knowledge.target, null);
assert.equal(knowledge.request.context.notes[0].text, note.text);
const answer = { answer: "Reply", searchQuery: "  timetable  ", replacement: "Replacement" };
assert.equal(context.knowledgeResult(answer, null, true).query, "timetable");
assert.equal(context.knowledgeResult(answer, null, false).replacement, "");
assert.equal(context.knowledgeResult(answer, note, false).replacement, answer.replacement);
assert.ok(context.knowledgeResult({ ...answer, searchQuery: null }, note, true).error);
assert.ok(context.knowledgeResult({ ...answer, searchQuery: "q".repeat(161) }, null, true).error);
assert.equal(context.markdownMatches([
    { type: "text", mime: "text/markdown", isProtected: true },
    ...Array.from({ length: 10 }, () => ({ type: "text", mime: "text/markdown" }))
]).length, 8);
