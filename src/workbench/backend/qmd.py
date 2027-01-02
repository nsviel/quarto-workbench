"""Slide and block structure of a QMD document, and exact-source structural edits.

The source is split into line ranges. No line is rewritten by a structural edit: ranges are
cut and pasted as written, only the blank lines at their seams are adjusted. Slide boundaries
follow what q2 does for Reveal (headings up to slide-level and horizontal rules, outside code
fences, comments and fenced divs); the renderer checks the result against the real deck.
"""

from collections import Counter
from dataclasses import dataclass, field
import hashlib
import html
import io
import re

# A fence opens at the margin or on the line of a list marker; backticks further on the line make it
# inline code. As for q2, what closes it is indented three spaces more than its list item at most.
FENCE = re.compile(r"^(?: {0,3}|[ \t]*(?:(?:[-+*]|\d{1,9}[.)])[ \t]+)+)(`{3,}(?=[^`]*$)|~{3,})")
FENCE_END = re.compile(r"^[ \t]*(`{3,}|~{3,})[ \t]*$")
# An escaped opening, or one inside a quoted attribute, starts no comment.
NOT_COMMENT = re.compile(r"""\\<!--|=[ \t]*("[^"]*<!--[^"]*"|'[^']*<!--[^']*')""")
METADATA_KEY = re.compile(r"^[A-Za-z_][\w-]*[ \t]*:(?:[ \t]|$)")
DIV = re.compile(r"^\s*:{3,}(.*)$")
# The Teaching quiz: a div of its slide, which the filter renders as a question and its answers.
QUIZ = re.compile(r"^\s*:{3,}\s*(?:\{[^}]*(?<![\w-])\.quiz(?![\w-])|quiz(?![\w-]))")
ANSWER = re.compile(r"^\s*:{3,}\s*(?:\{[^}]*(?<![\w-])\.answer(?![\w-])|answer(?![\w-]))")
# Up to three spaces before the marks still make a heading.
LIST_ITEM = re.compile(r"^[ \t]*(?:[-+*]|\d{1,9}[.)])[ \t]+")
HEADING = re.compile(r"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?[ \t]*$")
RULE = re.compile(r"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$")
# A bare marker; with a name after a colon, the older form, still read.
BLOCK_OPEN = re.compile(r"^[ \t]*<!--[ \t]*(BLOC|BLOCK)[ \t]*(?::[ \t]*(.*?))?[ \t]*-->[ \t]*$")
BLOCK_CLOSE = re.compile(r"^[ \t]*<!--[ \t]*/[ \t]*(?:BLOC|BLOCK)[ \t]*-->[ \t]*$")
# The metadata of a block: the comments on the lines right after its opening marker, up to the first
# other line. Further down, or after a blank line, a title comment is that of a slide.
BLOCK_TITLE = re.compile(r"^[ \t]*<!--[ \t]*title[ \t]*:((?:(?!-->).)*)-->[ \t]*$")
DURATION = re.compile(r"^[ \t]*<!--[ \t]*duration[ \t]*:((?:(?!-->).)*)-->[ \t]*$")
FRONT_DURATION = re.compile(r"^duration[ \t]*:[ \t]*(.*?)(?:[ \t]+#.*)?$")
DESCRIPTION = re.compile(r"^[ \t]*<!--[ \t]*description[ \t]*:")
# Editorial title of a slide, shown by the structure instead of its heading. Inside a
# commented-out slide its delimiters are escaped.
TITLE = re.compile(r"^[ \t]*<!(?:--|~~)[ \t]*title[ \t]*:(.*?)(?:--|~~)>[ \t]*$")
# A commented-out slide cannot keep comments of its own: HTML comments do not nest.
ESCAPES = (("<!--", "<!~~"), ("-->", "~~>"))
INLINE_CODE = re.compile(r"(`+)(?:(?!\1).)*\1")


class EditError(ValueError):
    pass


@dataclass
class Node:
    kind: str                       # document, block, section, slide
    start: int                      # first line, 0-based
    end: int = 0                    # line after the last one
    title: str = ""
    level: int = 0
    attributes: str = ""
    marker: str = ""                # heading, rule, implicit, title
    quiz: bool = False
    parts: list = field(default_factory=list)    # the slides it renders to, when several
    close: int | None = None        # line of the closing block comment
    keyword: str = "BLOC"
    hidden: bool = False
    opening: int | None = None      # line of the comment around a commented-out slide
    line: int = 0                   # line of the boundary of a slide, else of its first content
    name: str = ""                  # editorial title
    name_line: int | None = None    # line of its comment
    id: str = ""
    description: str = ""           # of a block
    legacy: bool = False            # a block named in its opening marker
    head_end: int = 0               # line after the marker and metadata of a block
    fields: dict = field(default_factory=dict)   # "title", "description" -> (first line, end)
    duration: int | None = None
    duration_problem: str = ""
    children: list = field(default_factory=list)

    def walk(self):
        yield self
        for child in self.children:
            yield from child.walk()


@dataclass
class Document:
    text: str
    lines: list
    body: int                       # first line after the front matter
    root: Node
    slide_level: int
    problem: str = ""               # why structural edits would be unsafe, else empty

    @property
    def revision(self):
        return revision(self.text)

    def nodes(self):
        return {node.id: node for node in self.root.walk()}

    def slides(self):
        return [node for node in self.root.walk() if node.kind == "slide"]

    def source(self, start, end):
        return "".join(self.lines[start:end])

    def content_end(self, start, end):
        """End of a range without its trailing blank lines."""
        while end > start and not self.lines[end - 1].strip():
            end -= 1
        return end


def split_lines(text):
    """Lines as q2 and the editor count them, ends kept: only a line feed breaks a line."""
    return io.StringIO(text, newline="\n").readlines()


def revision(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def plain_title(source):
    """Readable form of a heading's Markdown: spans, emphasis and shortcodes removed."""
    text = re.sub(r"\{\{<\s*(equal|nequal|arrow)\b[^>]*>\}\}",
                  lambda found: {"equal": "=", "nequal": "≠", "arrow": "→"}[found[1]], source)
    text = re.sub(r"\{\{<.*?>\}\}|<!--.*?-->", "", text)
    while True:
        # Innermost spans first: [[a]{.green} b]{.bold}.
        text, count = re.subn(r"\[([^\[\]]*)\]\{[^{}]*\}", r"\1", text)
        if not count:
            break
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"(\*\*|__|\*|`)", "", text)
    return " ".join(html.unescape(text).replace("\\", "").split())


def split_attributes(heading):
    """Separate the trailing {…} attribute block of a heading."""
    heading = heading.rstrip()
    if not heading.endswith("}"):
        return heading, ""
    depth = 0
    for index in range(len(heading) - 1, -1, -1):
        if heading[index] == "}":
            depth += 1
        elif heading[index] == "{":
            depth -= 1
            if not depth:
                # [text]{.class} and {{< shortcode >}} belong to the title.
                if index and heading[index - 1] in "]{":
                    break
                return heading[:index].rstrip(), heading[index + 1:-1].strip()
    return heading, ""


def front_matter_end(lines):
    # q2 accepts a byte order mark and blank lines before it.
    start = next((i for i, line in enumerate(lines) if line.lstrip("\ufeff").strip()), None)
    if start is None or lines[start].lstrip("\ufeff").rstrip() != "---":
        return 0
    for index in range(start + 1, len(lines)):
        if lines[index].rstrip() in ("---", "..."):
            return index + 1
    return 0


def front_matter_value(lines, body, key):
    for line in lines[:max(0, body - 1)]:
        found = re.match(rf"^\s*{re.escape(key)}\s*:\s*(.+?)(?:\s+#.*)?\s*$", line)
        if found:
            return found[1].strip("\"'")
    return ""


def boundary_kind(line, slide_level):
    """"heading" or "rule" when the line starts a slide."""
    found = HEADING.match(line)
    if found:
        return "heading" if len(found[1]) <= slide_level else ""
    return "rule" if RULE.match(line) else ""


def in_list_item(lines, index):
    """Whether an indented line belongs to a list item above it: its heading starts no slide."""
    indent = len(lines[index]) - len(lines[index].lstrip(" "))
    if not indent:
        return False
    for above in range(index - 1, -1, -1):
        line = lines[above]
        if not line.strip():
            continue
        item = LIST_ITEM.match(line)
        if item:
            if len(item[0]) <= indent:
                return True
        elif not line[0].isspace() and (not above or not lines[above - 1].strip()):
            break
    return False


def commented_slide(lines, index, slide_level):
    """Closing line of the comment opened at `index` when it holds whole slides, else None."""
    close = next((i for i in range(index + 1, len(lines)) if "-->" in lines[i]), None)
    if close is None or lines[close].strip() != "-->":
        return None
    inner = next((line.rstrip("\r\n") for line in lines[index + 1:close] if line.strip()), "")
    if not boundary_kind(inner, slide_level):
        return None
    # Text following the comment would be part of the slide above: then it is only a comment.
    after, comment = close + 1, False
    while after < len(lines):
        line = lines[after].strip()
        if comment or line.startswith("<!--") and not BLOCK_OPEN.match(line) and not BLOCK_CLOSE.match(line):
            comment = "-->" not in line
        elif line:
            return close if BLOCK_OPEN.match(line) or BLOCK_CLOSE.match(line) \
                or boundary_kind(lines[after].rstrip("\r\n"), slide_level) else None
        after += 1
    return close


def metadata_end(lines, index):
    """Closing line of the YAML block that starts at `index`, inside the document, else None."""
    if lines[index].rstrip() != "---" or index and lines[index - 1].strip() \
            or index + 1 >= len(lines) or not METADATA_KEY.match(lines[index + 1]):
        return None
    return next((i for i in range(index + 2, len(lines)) if lines[i].rstrip() in ("---", "...")), None)


def description_of(lines, index):
    """(line closing it, text) of the description comment that starts at `index`, else None."""
    if index >= len(lines) or not DESCRIPTION.match(lines[index]):
        return None
    close = next((i for i in range(index, len(lines)) if "-->" in lines[i]), None)
    if close is None or not lines[close].rstrip().endswith("-->"):
        return None
    inner = [line.rstrip("\r\n") for line in lines[index:close + 1]]
    inner[-1] = inner[-1].rstrip()[:-3].rstrip()
    inner[0] = DESCRIPTION.sub("", inner[0]).strip()
    text = "\n".join(inner).strip("\n")
    return close, unescaped(text)


def unescaped(text):
    for plain, escaped in ESCAPES:
        text = text.replace(escaped, plain)
    return text


def duration_seconds(value):
    """Positive whole seconds, from minutes by default, a suffix or a minutes:seconds clock."""
    found = re.fullmatch(r"([0-9]{1,9})(?:\s*(s|sec|min|h))?|([0-9]{1,11}):([0-5][0-9])", value.strip())
    if not found:
        return None
    if found[3] is not None:
        return (int(found[3]) * 60 + int(found[4])) or None
    return (int(found[1]) * {"s": 1, "sec": 1, "min": 60, "h": 3600}[found[2] or "min"]) or None


def read_duration(node, values):
    if len(values) == 1:
        node.duration = duration_seconds(values[0])
    if len(values) > 1:
        node.duration_problem = "Multiple duration values"
    elif values and node.duration is None:
        node.duration_problem = "Invalid duration: " + values[0]


def slide_duration(lines, slide):
    """Duration comments before implicit content or after an explicit boundary."""
    first = slide.start if slide.marker == "implicit" else slide.line + 1
    fields = []
    comment = False
    for index in range(first, slide.end):
        line = lines[index].strip()
        if slide.opening is not None:
            if line == "-->":
                break
            line = unescaped(line)
        if comment:
            comment = "-->" not in line
        elif found := DURATION.fullmatch(line):
            fields.append((index, found[1].strip()))
        elif line.startswith("<!--") and not BLOCK_OPEN.match(line) and not BLOCK_CLOSE.match(line):
            comment = "-->" not in line
        elif line:
            break
    if fields:
        slide.fields["duration"] = tuple(index for index, _ in fields)
    read_duration(slide, [value for _, value in fields])


def block_metadata(lines, marker, named):
    """(fields as (first line, end, text), line after them) of the block opened at
    `marker`. The older form, `named` in its marker, takes no title comment: it is a slide's."""
    found, index = {}, marker + 1
    durations = 0
    while index < len(lines):
        title = not named and "title" not in found and BLOCK_TITLE.match(lines[index].rstrip("\r\n"))
        if title:
            found["title"] = (index, index + 1, unescaped(title[1].strip()))
            index += 1
            continue
        duration = DURATION.fullmatch(lines[index].rstrip("\r\n"))
        if duration:
            durations += 1
            found[f"duration{durations}"] = (index, index + 1, duration[1].strip())
            index += 1
            continue
        described = "description" not in found and description_of(lines, index)
        if not described:
            break
        found["description"] = (index, described[0] + 1, described[1])
        index = described[0] + 1
    return found, index


def classify(lines, body, slide_level=2, spans=None, unclosed=None):
    """Return (kind, data) per body line: blank, comment, open, meta, close, heading, rule or text.

    `spans` receives (kind, first line, last line) of every code fence, div, formula and comment;
    `unclosed` the kind and first line of what nothing closes.
    """
    spans = [] if spans is None else spans
    divs, fence_at, comment_at, math_at = [], 0, 0, None
    result = [("front", None)] * body
    fence, fence_indent = "", 3
    comment = False
    depth = 0
    hidden_until = meta_until = -1
    for index in range(body, len(lines)):
        line = lines[index].rstrip("\r\n")
        if index < meta_until:
            # Its own kind: no slide may take it along as a comment written above it.
            result.append(("meta", None))
            continue
        if index <= hidden_until:
            result.append(("hiddenbody", None))
            continue
        if fence:
            found = FENCE_END.match(line)
            if found and found[1][0] == fence[0] and len(found[1]) >= len(fence) \
                    and found.start(1) <= fence_indent:
                fence = ""
                spans.append(("code", fence_at, index))
            result.append(("text", None))
            continue
        if math_at is not None:
            if "$$" in line:
                spans.append(("math", math_at, index))
                math_at = None
            result.append(("text", None))
            continue
        if comment:
            if "-->" in line:
                comment = "<!--" in line.rsplit("-->", 1)[1]
                spans.append(("comment", comment_at, index))
                comment_at = index
            result.append(("comment", None))
            continue
        if not line.strip():
            result.append(("blank", None))
            continue
        if depth == 0 and line.strip() == "<!--":
            close = commented_slide(lines, index, slide_level)
            if close is not None:
                hidden_until = close
                spans.append(("comment", index, close))
                result.append(("hidden", close))
                continue
        found = FENCE.match(line)
        if found:
            fence, fence_at = found[1], index
            fence_indent = found.start(1) + 3 if found[0][:found.start(1)].strip() else 3
            result.append(("text", None))
            continue
        if line.lstrip().startswith("$$") and line.count("$$") == 1:
            math_at = index
            result.append(("text", None))
            continue
        end = metadata_end(lines, index)
        if end is not None:
            # It shows nothing: like a comment, it goes with the slide it precedes.
            hidden_until = end
            result.append(("comment", None))
            continue
        if depth == 0:
            found = BLOCK_OPEN.match(line)
            if found:
                result.append(("open", (found[1], found[2])))
                meta_until = block_metadata(lines, index, found[2] is not None)[1]
                continue
            if BLOCK_CLOSE.match(line):
                result.append(("close", None))
                continue
        bare = NOT_COMMENT.sub("", INLINE_CODE.sub("", line))
        if bare.lstrip().startswith("<!--"):
            comment = "-->" not in bare.rsplit("<!--", 1)[1]
            tail = bare.rsplit("-->", 1)[1] if "-->" in bare else ""
            if comment:
                comment_at = index
            else:
                spans.append(("comment", index, index))
            result.append(("text" if tail.strip() else "comment", None))
            continue
        if "<!--" in bare:
            comment = "-->" not in bare.rsplit("<!--", 1)[1]
            comment_at = index
        found = DIV.match(line)
        if found:
            if found[1].strip().strip(":"):
                depth += 1
                divs.append(index)
            else:
                depth = max(0, depth - 1)
                if divs:
                    spans.append(("div", divs.pop(), index))
            result.append(("text", None))
            continue
        if depth == 0:
            found = HEADING.match(line)
            if found and not in_list_item(lines, index):
                result.append(("heading", (len(found[1]), found[2] or "")))
                continue
            # In a list, or right under text for underscores, a rule is only drawn.
            if RULE.match(line) and not in_list_item(lines, index) and not (
                    line.lstrip().startswith("_") and index > body and lines[index - 1].strip()
                    and result[index - 1][0] == "text"):
                result.append(("rule", None))
                continue
        result.append(("text", None))
    spans.extend(("div", start, len(lines) - 1) for start in divs)
    for kind, open_, start in (("code block", fence, fence_at), ("comment", comment, comment_at),
                               ("formula", math_at is not None, math_at)):
        if open_:
            spans.append(({"code block": "code", "formula": "math"}.get(kind, kind), start, len(lines) - 1))
            if unclosed is not None:
                unclosed.append((kind, start))
    return result


def title_comment(lines, slide):
    """(line, title) of the comment at the head of a slide: around its boundary, above any content."""
    comment = False
    for index in range(slide.start, slide.end):
        line = lines[index].strip()
        if comment:
            comment = "-->" not in line
            continue
        found = TITLE.match(line)
        if found:
            return index, found[1].strip()
        if line.startswith("<!--") and index != slide.opening:
            if BLOCK_OPEN.match(line) or BLOCK_CLOSE.match(line):
                break
            comment = "-->" not in line
        elif line and index != slide.opening and (index != slide.line or slide.marker == "implicit"):
            break
    return None, ""


def parts_of(lines, slide, spans):
    """The slides one source slide renders to, in deck order: [{label, start, end}], [] for one.

    The range of a part holds what it is written from; the first one is the whole slide, so the
    innermost range around a line tells which part it belongs to. A new kind of source that
    renders to several slides only has to be described here.
    """
    if not slide.quiz or slide.hidden:
        return []
    divs = sorted((first, last) for kind, first, last in spans
                  if kind == "div" and slide.start <= first < slide.end)
    quiz = next((span for span in divs if QUIZ.match(lines[span[0]])), None)
    answers = []
    for first, last in divs:
        around = [span for span in divs if span[0] < first and last <= span[1]]
        if around and around[-1] == quiz and ANSWER.match(lines[first]):
            answers.append((first, last + 1))
    if not answers:
        return []
    return [{"label": "Question", "start": slide.start, "end": slide.end}] + [
        {"label": "Answer" if len(answers) == 1 else f"Answer {number}", "start": start, "end": end}
        for number, (start, end) in enumerate(answers, 1)]


def hidden_section(lines, kinds, boundaries, position, level):
    """Whether a commented-out title still opens a section: nothing shown would belong to it.

    q2 ignores blocks, and the comment: a slide shown before the next title of this level or above
    would be in the section before, which is then what the structure has to say.
    """
    for _, kind, data in boundaries[position + 1:]:
        if kind != "slide" or len(data) > 3:
            continue
        marker, heading, line = data
        return marker == "heading" and heading[0] <= level
    return True


def parse(text, slide_level=None, default_level=2):
    lines = split_lines(text)
    body = front_matter_end(lines)
    if slide_level is None:
        value = front_matter_value(lines, body, "slide-level")
        slide_level = int(value) if value.isdigit() else default_level
    unclosed, spans = [], []
    kinds = classify(lines, body, slide_level, spans, unclosed)
    coded = {index for kind, first, last in spans if kind == "code" for index in range(first, last + 1)}
    problem = f"The {unclosed[0][0]} opened at line {unclosed[0][1] + 1} is never closed: close it " \
        "before reorganising slides." if unclosed else ""
    root = Node("document", 0, len(lines))
    target_values = []
    for line in lines[:max(0, body - 1)]:
        if match := FRONT_DURATION.fullmatch(line.rstrip()):
            value = match[1].strip()
            if len(value) >= 2 and value[0] in "\"'" and value[0] == value[-1]:
                value = value[1:-1]
            target_values.append(value)
    read_duration(root, target_values)

    # Boundaries: (line, kind, data). Comments written right above a boundary move with it.
    boundaries = []
    slide_open = False
    index = body
    while index < len(lines):
        kind, data = kinds[index]
        if kind in ("open", "close"):
            boundaries.append((index, kind, data))
            slide_open = False
        elif kind == "hidden":
            start = index
            while start > body and kinds[start - 1][0] == "comment" \
                    and not DURATION.fullmatch(lines[start - 1].rstrip("\r\n")):
                start -= 1
            if start > body and kinds[start - 1][0] not in ("blank", "meta", "open"):
                start = index
            first = next(i for i in range(index + 1, data) if lines[i].strip())
            inner = lines[first].rstrip("\r\n")
            marker, heading = boundary_kind(inner, slide_level), None
            title = next((found for found in (HEADING.match(line.rstrip("\r\n"))
                                              for line in lines[first:data]) if found), None)
            if marker == "heading":
                heading = (len(title[1]), title[2] or "")
            boundaries.append((start, "slide", (marker, heading, first, index)))
            slide_open = False
        elif kind == "rule" or kind == "heading" and data[0] <= slide_level:
            start = index
            while start > body and kinds[start - 1][0] == "comment" \
                    and not DURATION.fullmatch(lines[start - 1].rstrip("\r\n")):
                start -= 1
            if start > body and kinds[start - 1][0] not in ("blank", "meta", "open"):
                start = index
            marker = "rule" if kind == "rule" else "heading"
            boundaries.append((start, "slide", (marker, data, index)))
            slide_open = True
        elif kind in ("text", "heading") and not slide_open:
            # Nothing but blank lines sets its comments apart from a slide without heading or rule.
            start = index
            while start > body and kinds[start - 1][0] in ("comment", "blank"):
                start -= 1
            while kinds[start][0] == "blank":
                start += 1
            boundaries.append((start, "slide", ("implicit", None, index)))
            slide_open = True
        index += 1

    stack = [root]
    seen_slide = False
    for position, (start, kind, data) in enumerate(boundaries):
        end = boundaries[position + 1][0] if position + 1 < len(boundaries) else len(lines)
        if kind == "open":
            while stack[-1].kind == "section":
                stack.pop().end = start
            found, head_end = block_metadata(lines, start, data[1] is not None)
            node = Node("block", start, keyword=data[0], legacy=data[1] is not None, head_end=head_end,
                        title=data[1] if data[1] is not None else found.get("title", (0, 0, ""))[2],
                        description=found.get("description", (0, 0, ""))[2],
                        fields={name: span[:2] for name, span in found.items()})
            read_duration(node, [span[2] for key, span in found.items() if key.startswith("duration")])
            stack[-1].children.append(node)
            stack.append(node)
        elif kind == "close":
            if not any(item.kind == "block" for item in stack):
                continue            # An orphan marker stays where it is.
            while stack[-1].kind == "section":
                stack.pop().end = start
            node = stack.pop()
            node.close, node.end = start, end
        else:
            marker, heading, line, *opening = data
            # Text following a closing marker without a new boundary belongs to the slide before it.
            if marker == "implicit" and seen_slide and position and boundaries[position - 1][1] == "close":
                problem = problem or f"Line {line + 1} follows a closing block comment without a " \
                    "heading: move it inside the block or give it a heading before reorganising slides."
                continue
            seen_slide = True
            title, attributes, level = "", "", 0
            if marker == "heading":
                level = heading[0]
                title, attributes = split_attributes(heading[1])
            slide = Node("slide", start, end, plain_title(title), level, attributes, marker)
            slide.opening = opening[0] if opening else None
            # q2 gives the attribute of a section title to the whole section.
            slide.hidden = bool(opening) or 'visibility="hidden"' in attributes or any(
                item.kind == "section" and item.level < (level or slide_level)
                and 'visibility="hidden"' in item.children[0].attributes for item in stack)
            slide.line = line
            slide.quiz = any(QUIZ.match(lines[i]) for i in range(start, end) if i not in coded)
            slide.name_line, slide.name = title_comment(lines, slide)
            slide_duration(lines, slide)
            slide.parts = parts_of(lines, slide, spans)
            if marker == "heading" and level < slide_level \
                    and (not opening or hidden_section(lines, kinds, boundaries, position, level)):
                while stack[-1].kind == "section" and stack[-1].level >= level:
                    stack.pop().end = start
                section = Node("section", start, title=slide.title, level=level, name=slide.name)
                stack[-1].children.append(section)
                stack.append(section)
            stack[-1].children.append(slide)
    while len(stack) > 1:
        stack.pop().end = len(lines)

    # Sections and slides share an initial: their ids must not.
    prefixes = {"block": "b", "section": "h", "slide": "s"}
    counter = Counter()
    for node in root.walk():
        if node.kind == "document":
            node.id = "doc"
            continue
        counter[node.kind] += 1
        node.id = f"{prefixes[node.kind]}{counter[node.kind]}"
    return Document(text, lines, body, root, slide_level, problem)


# --- Structural edits ---------------------------------------------------------------------------

def newline_of(text):
    return "\r\n" if "\r\n" in text else "\n"


def ensure_safe(document):
    """A structural edit cuts ranges of lines: only where they are surely what they look like."""
    if document.problem:
        raise EditError(document.problem)


def selected_nodes(document, ids):
    """Outermost selected nodes in source order."""
    ensure_safe(document)
    nodes = document.nodes()
    chosen = []
    for identifier in ids:
        node = nodes.get(identifier)
        if node is None or node.kind == "document":
            raise EditError("The selection no longer matches the document.")
        chosen.append(node)
    chosen.sort(key=lambda node: (node.start, -node.end))
    result = []
    for node in chosen:
        if not result or node.start >= result[-1].end:
            result.append(node)
    if not result:
        raise EditError("Nothing is selected.")
    return result


def padded(chunk, newline):
    """End a pasted range with a blank line, keeping the ones it already has."""
    if not chunk.endswith(("\n", "\r")):
        chunk += newline
    if not chunk.splitlines()[-1:] or chunk.splitlines()[-1].strip():
        chunk += newline
    return chunk


@dataclass
class Item:
    """A node taken out of a document: its source, and where a rule must open it if need be."""
    kind: str
    source: str
    rule_at: int | None             # line of the chunk before which a slide without heading starts
    node: str                       # its id when it was taken


def item_of(document, node):
    first = next((item for item in node.walk() if item.kind == "slide"), None)
    # A slide without heading or rule would merge into the slide above it.
    rule_at = None
    if node.kind != "section" and first is not None and first.marker == "implicit":
        rule_at = first.start - node.start
    return Item(node.kind, document.source(node.start, node.end), rule_at, node.id)


def ready(document, item, position):
    """Source of an item, ready to be pasted at the given line."""
    if item.rule_at is None or position <= document.body:
        return item.source
    newline = newline_of(document.text)
    lines = split_lines(item.source)
    lines.insert(item.rule_at, "---" + newline + newline)
    return "".join(lines)


def chunk_of(document, node, position):
    """Source of a node, ready to be pasted at the given line."""
    return ready(document, item_of(document, node), position)


def splice(lines, position, chunks, newline):
    """Insert chunks before a line, with a blank line on each side."""
    head = "".join(lines[:position])
    tail = "".join(lines[position:])
    if head:
        head = padded(head, newline)
    pieces = [padded(chunk, newline) for chunk in chunks]
    return head + "".join(pieces) + tail


def restore_ending(original, result):
    """Keep the trailing blank lines of the original file."""
    newline = newline_of(original)
    stripped = result.rstrip("\r\n")
    ending = original[len(original.rstrip("\r\n")):]
    return stripped + (ending or newline)


def fingerprints(document, ignore_duration=False):
    """Slide contents regardless of position, used to check that an edit lost nothing."""
    result = []
    for slide in document.slides():
        duration = slide.fields.get("duration", ()) if ignore_duration else ()
        lines = [document.lines[index].strip() for index in range(slide.start, slide.end)
                 if index not in duration]
        while lines and (not lines[0] or RULE.match(lines[0])):
            lines.pop(0)
        lines = [line for line in lines
                 if line and not BLOCK_OPEN.match(line) and not BLOCK_CLOSE.match(line)]
        result.append("\n".join(lines))
    return Counter(result)


def check(before, after_text, added=(), removed=()):
    expected = fingerprints(before)
    for document, nodes, sign in [(item[0], item[1], 1) for item in added] + \
                                 [(item[0], item[1], -1) for item in removed]:
        for node in nodes:
            for slide in (item for item in node.walk() if item.kind == "slide"):
                key = fingerprints(Document(document.text, document.lines, document.body,
                                            Node("document", 0, children=[slide]),
                                            document.slide_level))
                for name, count in key.items():
                    expected[name] += sign * count
    actual = fingerprints(parse(after_text, before.slide_level))
    if +expected != +actual:
        raise EditError("This edit would change the content of slides; the document was left as is.")


def leading_comment(document):
    """True when a comment precedes the first slide: q2 then renders an extra, empty slide.

    Editorial metadata before implicit content belongs to that first source slide.
    """
    titled = False
    first = next(iter(document.slides()), None)
    timed = first.fields.get("duration", ()) if first and first.marker == "implicit" else ()
    for index in range(document.body, len(document.lines)):
        line = document.lines[index].strip()
        if index in timed:
            continue
        if TITLE.match(line):
            titled = True
        elif line:
            return line.startswith("<!--") \
                or titled and bool(boundary_kind(line, document.slide_level))
    return False


def refuse_leading_comment(before, after_text):
    if leading_comment(parse(after_text, before.slide_level)) and not leading_comment(before):
        raise EditError("Keep a slide outside any block at the top: a comment before the first slide "
                        "would add an empty slide to the presentation.")


def target_line(document, target, where):
    if target is None or target.kind == "document":
        return len(document.lines) if where != "before" else document.body
    if where == "before":
        return target.start
    if where == "inside":
        if target.kind == "block" and target.close is not None:
            return target.close
        if target.kind in ("block", "section"):
            return target.end
        raise EditError("Only blocks and sections can contain slides.")
    return target.end


def cut(document, nodes, position=0):
    """The lines without the nodes, and where `position` of the document is among them."""
    lines = list(document.lines)
    for node in reversed(nodes):
        removed = node.end - node.start
        del lines[node.start:node.end]
        # Lines brought together stay apart, or a comment would pass to the other slide.
        if 0 < node.start < len(lines) and lines[node.start - 1].strip() and lines[node.start].strip():
            lines.insert(node.start, newline_of(document.text))
            removed -= 1
        if node.end <= position:
            position -= removed
    return lines, position


def inserted(text, level, chunks):
    """Ids of the nodes now made of the inserted chunks: (kind, source, line), the nearest first."""
    result = parse(text, level)
    nodes = [node for node in result.root.walk() if node.kind != "document"]
    found = []
    for kind, chunk, line in chunks:
        source = chunk.strip()
        matches = [node for node in nodes
                   if node.kind == kind and result.source(node.start, node.end).strip() == source]
        if matches:
            found.append(min(matches, key=lambda node: abs(node.start - line)).id)
    return found


def insert(before, lines, position, kinds, chunks):
    """`chunks` spliced into `lines` of `before`: (text, ids of what was inserted).

    Refused when the slides already there would pass to another section, or leave theirs.
    """
    newline = newline_of(before.text)
    rest = parse("".join(lines), before.slide_level)
    text = restore_ending(before.text, splice(lines, position, chunks, newline))
    head = "".join(lines[:position])
    line = len(split_lines(padded(head, newline) if head else ""))
    placed = []
    for kind, chunk in zip(kinds, chunks):
        placed.append((kind, chunk, line))
        line += len(split_lines(padded(chunk, newline)))
    first = placed[0][2] if placed else position
    result = parse(text, before.slide_level)
    if result.problem and not rest.problem:
        raise EditError(result.problem)
    kept = [slide for slide in result.slides() if not first <= slide.start < line]
    old = rest.slides()
    if len(kept) != len(old) or section_paths(rest, old) != section_paths(result, kept):
        raise EditError("Dropped there, the slides that follow would change section. Choose a place "
                        "before a section or a block, or at the end of one.")
    refuse_leading_comment(before, text)
    return text, inserted(text, before.slide_level, placed)


def section_paths(document, slides):
    """For each slide of `slides`, the sections around it, told by the rank of their title slide."""
    rank = {slide.id: number for number, slide in enumerate(slides)}
    paths = {}

    def visit(node, path):
        if node.kind == "section":
            path = path + (rank.get(node.children[0].id),)
        if node.kind == "slide":
            paths[node.id] = path
        for child in node.children:
            visit(child, path)

    visit(document.root, ())
    return [paths[slide.id] for slide in slides]


def refuse_inside_itself(nodes, position, target=None):
    for node in nodes:
        if node.start < position < node.end or target is not None and target.id != "doc" \
                and node.start <= target.start and target.end <= node.end:
            raise EditError("A branch cannot be moved into itself.")


def move(document, ids, target_id, where):
    nodes = selected_nodes(document, ids)
    target = document.nodes().get(target_id)
    if target is None:
        raise EditError("The destination no longer exists.")
    position = target_line(document, target, where)
    refuse_inside_itself(nodes, position, target)
    chunks = [chunk_of(document, node, position) for node in nodes]
    lines, position = cut(document, nodes, position)
    text, selection = insert(document, lines, position, [node.kind for node in nodes], chunks)
    check(document, text)
    return text, selection


def clip(document, ids):
    """What a cut or a copy keeps of the selection."""
    return [item_of(document, node) for node in selected_nodes(document, ids)]


def locate(document, items):
    """Ids, now, of the nodes a cut took note of: found by their source, which must not have changed."""
    nodes = [node for node in document.root.walk() if node.kind != "document"]
    found = []
    for item in items:
        same = [node for node in nodes if node.kind == item.kind
                and document.source(node.start, node.end).strip() == item.source.strip()]
        exact = next((node for node in same if node.id == item.node), None)
        if exact is None and len(same) != 1:
            raise EditError("What was cut has changed since; cut it again.")
        found.append((exact or same[0]).id)
    return found


def paste(document, items, target_id, where, rewrite=lambda chunk: chunk, level=None):
    """Insert copies of `items`, with identifiers of their own where the document has theirs."""
    ensure_safe(document)
    target = document.nodes().get(target_id)
    if target is None:
        raise EditError("The destination no longer exists.")
    position = target_line(document, target, where)
    chunks, used = [], document.text
    for item in items:
        chunks.append(unique_identifiers_if_clash(rewrite(ready(document, item, position)), used))
        used += chunks[-1]
    text, selection = insert(document, document.lines, position, [item.kind for item in items], chunks)
    added = sum(len(parse(item.source, level or document.slide_level).slides()) for item in items)
    if len(parse(text, document.slide_level).slides()) != len(document.slides()) + added:
        raise EditError("The copy could not be inserted safely.")
    return text, selection


ATTRIBUTES = re.compile(r"(?<=[\]\) \t])\{[^{}<\n]*#[^{}\n]*\}|^:{3,}\s*\{[^{}\n]*#[^{}\n]*\}", re.M)


def outside_code(chunk, change):
    """Apply `change` to the lines of a chunk, leaving code blocks and inline code as written."""
    lines = split_lines(chunk)
    spans = []
    classify(lines, 0, spans=spans)
    coded = {index for kind, first, last in spans if kind == "code" for index in range(first, last + 1)}
    for index, line in enumerate(lines):
        if index in coded:
            continue
        pieces, at = [], 0
        for found in INLINE_CODE.finditer(line):
            pieces += [change(line[at:found.start()]), found[0]]
            at = found.end()
        lines[index] = "".join(pieces) + change(line[at:])
    return "".join(lines)


def unique_identifiers(chunk, text):
    """Give a copied chunk explicit identifiers that the document does not use yet."""
    def rename(found):
        name, number = found[1], 2
        while f"#{name}-{number}" in text:
            number += 1
        return f"#{name}-{number}"

    def attributes(found):
        return re.sub(r"(?<![\w&])#([A-Za-z][\w-]*)", rename, found[0])

    return outside_code(chunk, lambda part: ATTRIBUTES.sub(attributes, part))


def duplicate(document, ids):
    nodes = selected_nodes(document, ids)
    position = nodes[-1].end
    newline = newline_of(document.text)
    chunks = [unique_identifiers(chunk_of(document, node, position), document.text) for node in nodes]
    text, selection = insert(document, document.lines, position, [node.kind for node in nodes], chunks)
    result = parse(text, document.slide_level)
    if sum(fingerprints(result).values()) != sum(fingerprints(document).values()) + \
            sum(1 for node in nodes for item in node.walk() if item.kind == "slide"):
        raise EditError("The copy could not be inserted safely.")
    return text, selection


def delete(document, ids):
    nodes = selected_nodes(document, ids)
    text = restore_ending(document.text, "".join(cut(document, nodes)[0]))
    check(document, text, removed=[(document, nodes)])
    return text, []


def new_slide(document, target_id, title="Nouvelle slide"):
    ensure_safe(document)
    target = document.nodes().get(target_id) or document.root
    where = "inside" if target.kind == "block" else "after"
    position = target_line(document, target, where)
    newline = newline_of(document.text)
    # The empty title comment changes nothing until it is filled in.
    chunk = "#" * document.slide_level + " " + title + newline + "<!-- title: -->" + newline + newline
    text = restore_ending(document.text, splice(document.lines, position, [chunk], newline))
    result = parse(text, document.slide_level)
    if len(result.slides()) != len(document.slides()) + 1:
        raise EditError("A slide written here would stay inside what is above it: close that div first.")
    return text, inserted(text, document.slide_level, [("slide", chunk, position)])


def valid_name(name):
    name = " ".join(name.split())
    if not name or "-->" in name or "<!--" in name:
        raise EditError("Choose a block name without HTML comment delimiters.")
    return name


def keyword_of(document):
    return next((node.keyword for node in document.root.walk() if node.kind == "block"), "BLOC")


def group(document, ids, name):
    nodes = selected_nodes(document, ids)
    parents = {child.id: parent for parent in document.root.walk() for child in parent.children}
    parent = parents[nodes[0].id]
    siblings = [child.id for child in parent.children]
    if any(parents[node.id] is not parent for node in nodes) or \
            siblings[siblings.index(nodes[0].id):][:len(nodes)] != [node.id for node in nodes]:
        raise EditError("A block can only group neighbouring items of the same level.")
    newline = newline_of(document.text)
    keyword = keyword_of(document)
    title = valid_name(name) if name.split() else ""
    heading = comment_of("title", title, newline)
    start, end = nodes[0].start, nodes[-1].end
    inner = padded(document.source(start, end), newline)
    block = f"<!-- {keyword} -->{newline}{''.join(heading)}{newline}{inner}<!-- /{keyword} -->{newline}{newline}"
    lines = document.lines[:start] + document.lines[end:]
    text = restore_ending(document.text, splice(lines, start, [block], newline))
    check(document, text)
    refuse_leading_comment(document, text)
    return text, inserted(text, document.slide_level, [("block", block, start)])


def block_node(document, identifier):
    node = document.nodes().get(identifier)
    if node is None or node.kind != "block":
        raise EditError("Select a block.")
    return node


def comment_of(name, text, newline):
    """The lines of a metadata comment of a block, none for an empty text."""
    for plain, escaped in ESCAPES:
        text = text.replace(plain, escaped)
    if "\n" in text:
        lines = [f"<!-- {name}:"] + text.split("\n") + ["-->"]
    else:
        lines = [f"<!-- {name}: {text.strip()} -->"] if text.strip() else []
    return [line + newline for line in lines]


def edit_block(document, node, name, value):
    """Set one metadata field of a block, an empty value removing it. Only its lines change; a block
    named in its marker is first written in the present form."""
    newline = newline_of(document.text)
    parts = [(field, document.lines[first:end]) for field, (first, end)
             in sorted(node.fields.items(), key=lambda item: item[1])]
    marker = padded_line(document.lines[node.start], newline)
    if node.legacy:
        marker = f"<!-- {node.keyword} -->{newline}"
        parts.insert(0, ("title", comment_of("title", node.title, newline)))
    written = comment_of(name, value, newline)
    at = next((index for index, (field, _) in enumerate(parts) if field == name), None)
    if at is not None:
        parts[at] = (name, written)
    else:
        parts.insert(0 if name == "title" else len(parts), (name, written))
    header = [marker] + [line for _, lines in parts for line in lines]
    rest = document.lines[node.head_end:]
    # A comment that follows the block's own must not become one of them.
    if rest and (BLOCK_TITLE.match(rest[0].rstrip("\r\n")) or DESCRIPTION.match(rest[0])
                 or DURATION.fullmatch(rest[0].rstrip("\r\n"))):
        header.append(newline)
    result = "".join(document.lines[:node.start] + header + rest)
    if not rest and not document.text.endswith(("\n", "\r")):
        result = result.removesuffix(newline)
    changed = parse(result, document.slide_level)
    block = block_node(changed, node.id)
    wanted = {"title": node.title, "description": node.description,
              name: value if value.strip() else ""}
    if name == "description" and "\n" not in value:
        wanted[name] = value.strip()
    if (block.title, block.description) != (wanted["title"], wanted["description"]) \
            or [slide.name for slide in changed.slides()] != [slide.name for slide in document.slides()]:
        raise EditError("This block cannot be written safely; the document was left as is.")
    check(document, result)
    return result, [node.id]


def describe(document, identifier, text):
    """Write, replace or (empty) remove the description of a block."""
    ensure_safe(document)
    node = block_node(document, identifier)
    text = "\n".join(line.rstrip() for line in text.replace("\r\n", "\n").split("\n")).strip("\n")
    if any(escaped in text for _, escaped in ESCAPES):
        raise EditError("Choose a description without “<!~~” or “~~>”.")
    return edit_block(document, node, "description", text)


def set_duration(document, identifier, value):
    """Change only the duration metadata of one block or source slide."""
    ensure_safe(document)
    node = document.nodes().get(identifier)
    if node is None or node.kind not in ("slide", "block"):
        raise EditError("Select a block or source slide.")
    value = value.strip()
    seconds = duration_seconds(value) if value else None
    if value and seconds is None:
        raise EditError("Enter a positive duration such as 90s, 2min or 1:30, or leave it empty.")
    newline = newline_of(document.text)
    block = node.kind == "block"
    if block:
        fields = sorted(first for name, (first, _) in node.fields.items() if name.startswith("duration"))
        at = fields[0] if fields else node.head_end
    else:
        fields = node.fields.get("duration", ())
        at = fields[0] if fields else node.start if node.marker == "implicit" else node.line + 1
    lines = list(document.lines)
    for index in reversed(fields):
        del lines[index]
    if seconds is not None:
        label = f"{seconds // 60}:{seconds % 60:02d}"
        written = f"<!-- duration: {label} -->"
        if not block and node.opening is not None:
            written = written.replace("<!--", "<!~~").replace("-->", "~~>")
        if at and not lines[at - 1].endswith(("\n", "\r")):
            lines[at - 1] += newline
        if fields:
            original = document.lines[at]
            opening, tail = original.split(":", 1)
            closer = "~~>" if not block and node.opening is not None else "-->"
            previous, ending = tail.split(closer, 1)
            leading = previous[:len(previous) - len(previous.lstrip())]
            trailing = previous[len(previous.rstrip()):] if previous.strip() else ""
            lines.insert(at, opening + ":" + leading + label + trailing + closer + ending)
        else:
            lines.insert(at, written + newline)
        if not fields and not block and node.marker == "implicit" and any(n.kind == "block" and n.head_end == at
                                               for n in document.root.walk()):
            lines.insert(at, newline)
    result = "".join(lines)
    if not document.text.endswith(("\n", "\r")):
        result = result.removesuffix(newline)
    changed = parse(result, document.slide_level)
    updated = changed.nodes().get(identifier)
    def others(doc):
        return [(n.id, n.kind, n.hidden, n.quiz, n.duration, n.duration_problem)
                for n in doc.root.walk() if n.id != identifier]

    def slide_sources(doc):
        return [doc.source(slide.start, slide.end) for slide in doc.slides()]

    if (changed.problem or not updated or updated.kind != node.kind or updated.duration != seconds
            or updated.duration_problem or (updated.hidden, updated.quiz) != (node.hidden, node.quiz)
            or others(changed) != others(document)
            or (slide_sources(document) != slide_sources(changed) if block
                else fingerprints(document, True) != fingerprints(changed, True))
            or section_paths(document, document.slides()) != section_paths(changed, changed.slides())):
        raise EditError("The duration cannot be written safely; the document was left as is.")
    return result, [identifier]


def ungroup(document, identifier):
    ensure_safe(document)
    node = block_node(document, identifier)
    lines = list(document.lines)
    # The metadata belongs to the block and goes with its markers.
    for first, end in ([(node.close, node.close + 1)] if node.close is not None else []) \
            + [(node.start, node.head_end)]:
        del lines[first:end]
        if first < len(lines) and not lines[first].strip():
            del lines[first]
    # What followed must not pass to a block around this one.
    at = node.start
    if 0 < at < len(lines) and lines[at - 1].strip() \
            and (BLOCK_TITLE.match(lines[at].rstrip("\r\n")) or DESCRIPTION.match(lines[at])):
        lines.insert(at, newline_of(document.text))
    text = restore_ending(document.text, "".join(lines))
    check(document, text)
    return text, []


def toggle_hidden(document, ids):
    """Comment the selected slides out, or restore them when they all are already."""
    nodes = selected_nodes(document, ids)
    slides = [item for node in nodes for item in node.walk() if item.kind == "slide"]
    show = all(slide.opening is not None for slide in slides)
    targets = [slide for slide in slides if show or slide.opening is None]
    newline = newline_of(document.text)
    lines = list(document.lines)
    kinds = classify(lines, document.body, document.slide_level)
    for slide in reversed(targets):
        if show:
            first, last = slide.opening, kinds[slide.opening][1]
            inner = "".join(lines[first + 1:last])
            for plain, escaped in ESCAPES:
                inner = inner.replace(escaped, plain)
            lines[first:last + 1] = [inner]
            continue
        # Comments written above the slide stay outside, above it.
        first = next((i for i in range(slide.start, slide.end)
                      if kinds[i][0] not in ("blank", "comment")), None)
        if first is None:
            raise EditError("This slide has nothing to hide.")
        if slide.marker == "implicit":
            first = min((first, *slide.fields.get("duration", ())))
        last = document.content_end(first, slide.end)
        inner = padded_line("".join(lines[first:last]), newline)
        for plain, escaped in ESCAPES:
            if escaped in inner:
                raise EditError(f"This slide already contains “{escaped}”; comment it by hand.")
            inner = inner.replace(plain, escaped)
        # Without heading or rule, nothing would tell the commented text is a slide.
        if slide.marker == "implicit":
            inner = "---" + newline + newline + inner
        lines[first:last] = [f"<!--{newline}{inner}-->{newline}"]
    text = "".join(lines)
    if not document.text.endswith(("\n", "\r")):
        text = text.removesuffix(newline)
    result = parse(text, document.slide_level)
    changed = {slide.id for slide in targets}
    if len(result.slides()) != len(document.slides()) or \
            any((item.opening is None) != show for item in result.slides() if item.id in changed):
        raise EditError("This slide cannot be commented out safely; the document was left as is.")
    if section_paths(document, document.slides()) != section_paths(result, result.slides()):
        raise EditError("Show the whole section: its title is hidden, this slide would join the section "
                        "before." if show else "Hiding this section title alone would move its slides into "
                        "the section before. Hide the whole section instead.")
    if not show:
        refuse_leading_comment(document, text)
    return text, [node.id for node in nodes]


def padded_line(chunk, newline):
    return chunk if chunk.endswith(("\n", "\r")) else chunk + newline


def rename(document, identifier, name):
    """Name a block, or set the title comment of a slide; an empty title removes it."""
    ensure_safe(document)
    node = document.nodes().get(identifier)
    if node is None or node.kind == "document":
        raise EditError("The selection no longer matches the document.")
    newline = newline_of(document.text)
    lines = list(document.lines)
    if node.kind == "block":
        return edit_block(document, node, "title", valid_name(name) if name.split() else "")
    slide = node if node.kind == "slide" else node.children[0]
    name = " ".join(name.split())
    if any(delimiter in name for pair in ESCAPES for delimiter in pair):
        raise EditError("Choose a title without HTML comment delimiters.")
    comment = f"<!-- title: {name} -->"
    # Only inside the wrapper of a hidden slide: a comment written above it stays a plain one.
    if slide.opening is not None and (slide.name_line is None or slide.name_line > slide.opening):
        for plain, escaped in ESCAPES:
            comment = comment.replace(plain, escaped)
    at = slide.name_line
    if at is not None and name:
        lines[at] = comment + newline
    elif at is not None:
        del lines[at]
        if 0 < at < len(lines) and not lines[at - 1].strip() and not lines[at].strip():
            del lines[at]
    elif name:
        added = [comment + newline]
        if slide.marker == "implicit":
            at = slide.line
        else:
            at = slide.line + 1
            # Right under a rule, a line would open a metadata block.
            if slide.marker == "rule":
                added.insert(0, newline)
            lines[at - 1] = padded_line(lines[at - 1], newline)
        if at < len(lines) and lines[at].strip():
            added.append(newline)
        # Right after a bare marker or its metadata, it would name the block.
        if any(block.kind == "block" and not block.legacy and block.head_end == at
               for block in document.root.walk()):
            added.insert(0, newline)
        lines[at:at] = added
    text = "".join(lines)
    if text != document.text:
        refuse_leading_comment(document, text)
    return text, [identifier]


def transfer(source, ids, destination, target_id, where, rewrite=lambda chunk: chunk, keep=False):
    """Move or copy branches to another document. Returns (source text, destination text, ids)."""
    nodes = selected_nodes(source, ids)
    ensure_safe(destination)
    target = destination.nodes().get(target_id)
    if target is None:
        raise EditError("The destination no longer exists.")
    position = target_line(destination, target, where)
    if destination is source:
        refuse_inside_itself(nodes, position)
    chunks, used = [], destination.text
    for node in nodes:
        chunks.append(unique_identifiers_if_clash(rewrite(chunk_of(source, node, position)), used))
        used += chunks[-1]
    result_text, selection = insert(destination, destination.lines, position,
                                    [node.kind for node in nodes], chunks)
    expected = sum(fingerprints(destination).values()) + \
        sum(1 for node in nodes for item in node.walk() if item.kind == "slide")
    if sum(fingerprints(parse(result_text, destination.slide_level)).values()) != expected:
        raise EditError("The destination cannot receive this content safely.")
    source_text = source.text if keep else delete(source, ids)[0]
    return source_text, result_text, selection


def unique_identifiers_if_clash(chunk, text):
    found = []

    def note(part):
        found.extend(re.findall(r"\{[^{}\n]*?(?<![\w&])#([A-Za-z][\w-]*)", part))
        return part

    outside_code(chunk, note)
    if any(re.search(rf"\{{[^{{}}\n]*#{re.escape(name)}(?![\w-])", text) for name in found):
        return unique_identifiers(chunk, text)
    return chunk


def tree(document):
    def serial(node):
        return {
            "id": node.id, "kind": node.kind, "title": node.title, "level": node.level,
            "start": node.start, "end": node.end, "close": node.close,
            "textEnd": document.content_end(node.start, node.end),
            "attributes": node.attributes, "marker": node.marker, "hidden": node.hidden, "quiz": node.quiz,
            "parts": node.parts, "description": node.description,
            "duration": node.duration, "durationProblem": node.duration_problem,
            "commented": node.opening is not None, "name": node.name,
            "excerpt": excerpt(document, node) if node.kind == "slide" and not node.title else "",
            "children": [serial(child) for child in node.children],
        }
    return serial(document.root)


def gaps(document, start, end):
    """Where the slides shown in lines [start, end) end: [{line (of the document), apart}].

    `line` is the first one that is not blank after the slide's content, `end` when there is none
    shown; inside a commented-out slide, it is the line closing it. The fences closing its divs are
    part of the slide's content. `apart` says that text added there needs a blank line before what
    follows.
    """
    found = {}
    lines = document.lines
    for slide in document.slides():
        last = document.content_end(slide.start, slide.end)
        closing = last - 1 > slide.start and slide.opening is not None and lines[last - 1].strip() == "-->"
        if closing:
            last -= 1
        if not start < last <= end or slide.start < start:
            continue
        following = last
        while following < end and not lines[following].strip():
            following += 1
        apart = not closing and (following < end or end < len(lines) and bool(lines[end].strip()))
        found[following] = apart
    return [{"line": line, "apart": apart} for line, apart in sorted(found.items())]


def excerpt(document, node):
    for line in document.lines[node.start:node.end]:
        line = line.strip()
        image = re.search(r"(?:image|data-background-image)\s*=\s*\"?([^\s\"}]+)", line)
        if image:
            return image[1]
        if line and not RULE.match(line) and not line.startswith((":::", "<!--", "{{<", "```")):
            text = plain_title(split_attributes(line.lstrip("#").strip())[0])
            if text:
                return text[:60]
    return ""
