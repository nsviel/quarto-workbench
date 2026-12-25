"""Syntax tokens of the text shown in the editor, from one persistent `q2 lsp`.

Q2 owns the QMD grammar: nothing here reads the source. The whole document is analysed, with the
unsaved buffer in place of the lines it came from, and the tokens of those lines are returned.
Positions are those of the protocol, UTF-16 units, which are what Qt counts too.
"""

import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import threading
import time

import qmd

TIMEOUT = 5.0
FAILURES = 3                        # in a row, before giving up for the session
ERROR = 1                           # LSP diagnostic severity


class ServerError(Exception):
    pass


def server_command():
    return [shutil.which("q2") or str(Path.home() / ".local/bin/q2"), "lsp"]


class LanguageServer:
    """The few messages of the protocol this needs, one document open at a time."""

    def __init__(self, command=None):
        self.command = command
        self.process = None
        self.uri = None
        self.counter = 0            # request ids and document versions

    def start(self):
        self.buffer, self.uri = b"", None
        self.process = subprocess.Popen(self.command or server_command(), stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        deadline = time.monotonic() + TIMEOUT
        self.counter += 1
        self.send("initialize", {"processId": None, "rootUri": None, "capabilities": {}}, self.counter)
        result = self.response(self.counter, deadline)
        self.legend = result["capabilities"]["semanticTokensProvider"]["legend"]["tokenTypes"]
        self.send("initialized", {})

    def stop(self):
        if self.process:
            self.process.kill()
            self.process.wait()
            for pipe in (self.process.stdin, self.process.stdout):
                try:
                    pipe.close()
                except OSError:
                    pass
            self.process = None

    def send(self, method, params, identifier=None):
        message = {"jsonrpc": "2.0", "method": method, "params": params}
        if identifier is not None:
            message["id"] = identifier
        body = json.dumps(message).encode()
        self.process.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.process.stdin.flush()

    def receive(self, deadline):
        while True:
            header = self.buffer.find(b"\r\n\r\n")
            if header >= 0:
                length = int(self.buffer[:header].split(b"Content-Length:")[1].split()[0])
                end = header + 4 + length
                if len(self.buffer) >= end:
                    message, self.buffer = self.buffer[header + 4:end], self.buffer[end:]
                    return json.loads(message)
            output = self.process.stdout.fileno()
            if not select.select([output], [], [], max(0, deadline - time.monotonic()))[0]:
                raise ServerError("no answer")
            data = os.read(output, 1 << 16)
            if not data:
                raise ServerError("closed")
            self.buffer += data

    def response(self, identifier, deadline):
        while True:
            message = self.receive(deadline)
            if message.get("id") == identifier and "method" not in message:
                if "error" in message:
                    raise ServerError(str(message["error"].get("message")))
                return message.get("result")

    def analyse(self, uri, text):
        """Return ([(line, column, length, type)], [(line, code) of every error])."""
        if self.process is None or self.process.poll() is not None:
            self.stop()
            self.start()
        deadline = time.monotonic() + TIMEOUT
        self.counter += 1
        version = self.counter
        if uri == self.uri:
            self.send("textDocument/didChange", {"textDocument": {"uri": uri, "version": version},
                                                 "contentChanges": [{"text": text}]})
        else:
            if self.uri:
                self.send("textDocument/didClose", {"textDocument": {"uri": self.uri}})
            self.send("textDocument/didOpen", {"textDocument": {
                "uri": uri, "languageId": "quarto", "version": version, "text": text}})
            self.uri = uri
        self.send("textDocument/semanticTokens/full", {"textDocument": {"uri": uri}}, version)
        # The diagnostics of this version say whether parsing stopped; they come on their own.
        result = errors = None
        answered = False
        while not answered or errors is None:
            message = self.receive(deadline)
            if message.get("id") == version and "method" not in message:
                if "error" in message:
                    raise ServerError(str(message["error"].get("message")))
                result, answered = message.get("result"), True
            elif message.get("method") == "textDocument/publishDiagnostics" \
                    and message["params"].get("version") == version:
                errors = [(item["range"]["start"]["line"], str(item.get("code", "")))
                          for item in message["params"]["diagnostics"] if item.get("severity") == ERROR]
        data = (result or {}).get("data", [])
        tokens = []
        line = column = 0
        for at in range(0, len(data), 5):
            down, across, length, kind = data[at:at + 4]
            line += down
            column = across if down else column + across
            tokens.append((line, column, length, self.legend[kind]))
        return tokens, errors


def compose(source, start, base, text, written=None):
    """The document with the editor's buffer in place; return (text, first line, number of lines)."""
    def split(value):
        return [line.rstrip("\r\n") for line in qmd.split_lines(value)]

    lines = split(source)
    shown = text.split("\n")
    start = max(0, min(start, len(lines)))
    replaced = split(base)
    # A save may have reached the file before the editor heard of it.
    # The file then holds what was `written`: the buffer without its unused blank lines.
    if lines[start:start + len(replaced)] != replaced:
        saved = shown if written is None else split(written)
        if lines[start:start + len(saved)] == saved:
            replaced = saved
    lines[start:start + len(replaced)] = shown
    return "\n".join(lines) + "\n", start, len(shown)


def project(tokens, errors, first, count):
    """Tokens of lines [first, first + count), and how many of those lines were really analysed."""
    broken = broken_at(errors)
    fresh = count if broken is None else max(0, min(count, broken - first))
    lines = [[] for _ in range(count)]
    for line, column, length, kind in tokens:
        if first <= line < first + count:
            lines[line - first].append([column, length, kind])
    return lines, fresh


def broken_at(errors):
    """Line where parsing stopped: past it, Q2 gives only scattered tokens. YAML errors (Q-1) do not."""
    return min((line for line, code in errors if not code.startswith("Q-1-")), default=None)


def highlight(server, uri, source, start, base, text, written=None):
    document, first, count = compose(source, start, base, text, written)
    tokens, errors = server.analyse(uri, document)
    lines, fresh = project(tokens, errors, first, count)
    if fresh == 0 and first and (broken_at(errors) or 0) < first:
        # Broken above the selection: analyse it alone. The blank line keeps a rule from
        # being read as front matter.
        tokens, errors = server.analyse(uri, "\n" + text + "\n")
        lines, fresh = project(tokens, errors, 1, count)
    return lines, fresh


class Highlighter(threading.Thread):
    """Answers the latest request only, so typing never waits and old answers are dropped."""

    def __init__(self, emit, command=None):
        super().__init__(daemon=True)
        self.emit = emit
        self.server = LanguageServer(command)
        self.condition = threading.Condition()
        self.pending = None
        self.stopping = False
        self.failures = 0
        self.warned = False

    def submit(self, **request):
        with self.condition:
            self.pending = request
            self.condition.notify()

    def shutdown(self):
        with self.condition:
            self.stopping = True
            self.condition.notify()

    def run(self):
        while True:
            with self.condition:
                while self.pending is None and not self.stopping:
                    self.condition.wait()
                if self.stopping:
                    break
                request, self.pending = self.pending, None
            self.answer(**request)
        self.server.stop()

    def answer(self, doc, source, start, base, text, token, written=None):
        lines = None
        if self.failures < FAILURES:
            try:
                lines, fresh = highlight(self.server, Path(doc).as_uri(), source, start, base, text,
                                         written)
                self.failures = 0
            except (ServerError, OSError, ValueError, KeyError, IndexError, TypeError):
                self.server.stop()
                self.failures += 1
                if not self.warned:
                    self.warned = True
                    self.emit("notice", message="Syntax colouring is unavailable: q2 lsp did not answer.")
        if self.pending is not None:
            return
        if lines is None:
            self.emit("syntax", doc=doc, token=token, unavailable=True)
        else:
            self.emit("syntax", doc=doc, token=token, lines=lines, fresh=fresh)
