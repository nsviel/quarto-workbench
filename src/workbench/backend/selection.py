"""The ranges a selection can grow to: the next one that strictly contains it.

Nothing new is parsed. Inside a line: words, the tokens `q2 lsp` gave the editor, and the pairs of
delimiters around them. Around it: the code fences, divs and comments the structure reader already
tracks, then its slides, sections and blocks. The margin of the editor draws these same ranges.
"""

import re

import qmd

WORD = re.compile(r"\w+(?:['’\-]\w+)*")
ITEM = re.compile(r"^(\s*)(?:[-+*]|\d+[.)])\s")
BRACKETS = {")": "(", "]": "[", "}": "{"}
EMPHASIS = ("***", "**", "*", "__", "_", "~~", "^", "~")


def units(text):
    """Length in UTF-16 units, what Qt and the protocol count."""
    return len(text.encode("utf-16-le")) // 2


def index_of(line, column):
    return len(line.encode("utf-16-le")[:2 * column].decode("utf-16-le", "ignore"))


def pairs(text, punctuation):
    """(open, open end, close, close end) of the delimiters paired inside `text`."""
    found, stack, quotes = [], [], {}
    for at, character in enumerate(text):
        if character in "([{":
            stack.append((character, at))
        elif character in BRACKETS:
            while stack:
                opening, start = stack.pop()
                if opening == BRACKETS[character]:
                    found.append((start, start + 1, at, at + 1))
                    break
        elif character in "\"`":
            if character in quotes:
                start = quotes.pop(character)
                found.append((start, start + 1, at, at + 1))
            else:
                quotes[character] = at
        elif character == "\n":
            quotes.clear()
    # Emphasis delimiters are those Q2 says are punctuation: a lone `*` in prose is not one.
    opened = {}
    for start, end in punctuation:
        mark = text[start:end]
        if mark not in EMPHASIS:
            continue
        if mark in opened:
            first = opened.pop(mark)
            found.append((first, first + len(mark), start, end))
        else:
            opened[mark] = start
    return found


def inline(text, punctuation):
    """Ranges of the expressions of a paragraph."""
    result, around = [], {}
    for start, inner, close, end in pairs(text, punctuation):
        result += [(inner, close), (start, end)]
        around[start] = end
    # A link, image or span goes with its target and attributes: [text](url){.class}, `code`{.py}.
    for start, end in around.items():
        if text[start] in "[`":
            whole = end
            while whole < len(text) and text[whole] in "({" and whole in around:
                whole = around[whole]
            if whole != end:
                head = start - 1 if start and text[start - 1] == "!" else start
                result.append((head, whole))
    return result


def label(kind, first_line):
    """What the margin calls a construct, from the line that opens it."""
    if kind == "div":
        found = re.search(r"\.([\w-]+)", first_line) or re.search(r":{3,}\s*([\w-]+)", first_line)
        return found[1] if found else "div"
    if kind == "code":
        found = re.search(r"[\w-]+", first_line)
        return "code · " + found[0] if found else "code"
    return {"front": "front matter"}.get(kind, kind)


class Structure:
    """The ranges of lines of a document that hold together."""

    def __init__(self, document):
        self.lines = [line.rstrip("\r\n") for line in document.lines]
        self.spans = []             # (kind, first line, last line) of fences, divs, comments
        kinds = qmd.classify(document.lines, document.body, document.slide_level, self.spans)
        if document.body:
            self.spans.append(("front", 0, document.body - 1))
        self.nodes = []             # (node, first line, last line)
        for node in document.root.walk():
            if node.kind != "document":
                found = self.trim(node.start, document.content_end(node.start, node.end) - 1)
                if found:
                    self.nodes.append((node, *found))
        self.delimiters = {index for index, (kind, _) in enumerate(kinds)
                           if kind in ("heading", "rule", "open", "close")}
        for _, first, last in self.spans:
            self.delimiters.update((first, last))

    def trim(self, first, last):
        """The range without its blank ends, or None when nothing is left."""
        while first <= last and not self.lines[first].strip():
            first += 1
        while last >= first and not self.lines[last].strip():
            last -= 1
        return (first, last) if first <= last else None

    def paragraph(self, row):
        """Neighbouring lines of text, stopping at blank lines and delimiters."""
        first = last = row
        if row not in self.delimiters:
            while first and first - 1 not in self.delimiters and self.lines[first - 1].strip():
                first -= 1
            while last + 1 < len(self.lines) and last + 1 not in self.delimiters and self.lines[last + 1].strip():
                last += 1
        return first, last


def structures(document, shown, count):
    """What the margin draws over lines [shown, shown + count): the structures wholly shown.

    Paragraphs are listed too; the margin only draws the one under the pointer.
    """
    structure, end = Structure(document), shown + count - 1
    found = {}                      # (first, last) -> entry; a node wins over the construct it is
    for kind, first, last in structure.spans:
        if last > first:
            found[first, last] = {"kind": kind, "label": label(kind, structure.lines[first]), "node": ""}
    for node, first, last in structure.nodes:       # a slide comes after its section and wins
        name = "block · " + node.title if node.kind == "block" else node.kind
        found[first, last] = {"kind": node.kind, "label": name, "node": node.id}
    row = max(shown, document.body)
    while row <= min(end, len(structure.lines) - 1):
        if structure.lines[row].strip() and row not in structure.delimiters:
            first, last = structure.paragraph(row)
            found.setdefault((first, last), {"kind": "paragraph", "label": "paragraph", "node": ""})
            row = last
        row += 1
    return [{"first": first, "last": last, **entry} for (first, last), entry in sorted(found.items())
            if shown <= first and last <= end]


def candidates(document, shown, tokens, at):
    """Every (start, end, node id) around offset `at`, in code points of `document.text`."""
    lines = [line.rstrip("\r\n") for line in document.lines]
    offsets, total = [], 0
    for line in document.lines:
        offsets.append(total)
        total += len(line)
    if not lines:
        return []
    row = max(index for index, offset in enumerate(offsets) if offset <= at)
    structure = Structure(document)

    def whole(first, last, node=""):
        found = structure.trim(first, last)
        return [(offsets[found[0]], offsets[found[1]] + len(lines[found[1]]), node)] if found else []

    result = []
    for node, first, last in structure.nodes:
        result += whole(first, last, node.id)
    spans = structure.spans
    for _, first, last in spans:
        result += whole(first, last) + whole(first + 1, last - 1)

    punctuation = []
    for index, line in enumerate(tokens):
        number = shown + index
        if number >= len(lines):
            break
        for column, length, kind in line:
            start = index_of(lines[number], column)
            end = index_of(lines[number], column + length)
            piece = lines[number][start:end]
            start += len(piece) - len(piece.lstrip())
            end -= len(piece) - len(piece.rstrip())
            if start >= end:
                continue
            start, end = offsets[number] + start, offsets[number] + end
            if kind == "qmdPunctuation":
                punctuation.append((start, end))
            else:
                result.append((start, end, ""))

    for found in WORD.finditer(lines[row]):
        result.append((offsets[row] + found.start(), offsets[row] + found.end(), ""))
    if not lines[row].strip():
        return result
    if any(kind == "code" and first < row < last for kind, first, last in spans):
        result.append((offsets[row] + len(lines[row]) - len(lines[row].lstrip()),
                       offsets[row] + len(lines[row].rstrip()), ""))

    first, last = structure.paragraph(row)
    result += whole(first, last)
    items = [(index, len(found[1])) for index in range(first, last + 1)
             if (found := ITEM.match(lines[index]))]
    for index, indent in items:
        end = next((other - 1 for other, depth in items if other > index and depth <= indent), last)
        if index <= row <= end:
            result += whole(index, end)
    base = offsets[first]
    text = document.text[base:offsets[last] + len(lines[last])]
    marks = [(start - base, end - base) for start, end in punctuation
             if base <= start and end - base <= len(text)]
    result += [(start + base, end + base, "") for start, end in inline(text, marks)]
    return result


def expand(document, shown, tokens, first, last):
    """The smallest range strictly around [first, last], each a (line, UTF-16 column).

    `shown` is the line of `tokens[0]`. Returns {"from", "to", "node"} or None at the top.
    """
    offsets, total = [], 0
    for line in document.lines:
        offsets.append(total)
        total += len(line)

    def offset(position):
        row = max(0, min(int(position[0]), len(document.lines) - 1))
        return offsets[row] + index_of(document.lines[row].rstrip("\r\n"), int(position[1]))

    def position(at):
        row = max(index for index, start in enumerate(offsets) if start <= at)
        return [row, units(document.lines[row][:at - offsets[row]])]

    if not document.lines:
        return None
    low, high = offset(first), offset(last)
    wider = [(end - start, not node, -number, start, end, node)
             for number, (start, end, node) in enumerate(candidates(document, shown, tokens, low))
             if start <= low and high <= end and start < end and (start, end) != (low, high)]
    if not wider:
        return None
    *_, start, end, node = min(wider)
    return {"from": position(start), "to": position(end), "node": node}
