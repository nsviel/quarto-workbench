"""What content needs when it goes to another presentation: planned here, written by nobody here.

Only references written as such are followed: Markdown links and images, the attributes and
shortcodes that name a file, `url()` and included files. Code is never rewritten.
"""

import filecmp
import os
from pathlib import Path
import re
from urllib.parse import quote, unquote

import project
import qmd

REFERENCE = [
    re.compile(r"\]\(\s*<?(?P<value>[^)>\n]+?)>?(?:\s+\"[^\"\n]*\")?\s*\)"),
    re.compile(r"(?:image|video|src|poster|href|data-background-image|data-background-video|data-background|"
               r"background-image|background-video)\s*=\s*\"(?P<value>[^\"\n]+)\""),
    re.compile(r"(?:image|video|background-image|background-video)=(?P<value>[^\s\"'{}]+)"),
    re.compile(r"url\(\s*['\"]?(?P<value>[^'\")\n]+)['\"]?\s*\)"),
]
SHORTCODE = re.compile(r"(?<!\{)\{\{<\s*(?P<name>video|include|embed)\s+(?:\"(?P<quoted>[^\"\n]+)\"|"
                       r"(?P<value>[^\s\">]+))")
# Where the course extensions look up a bare file name such as {image=scale.svg}.
LOOKUP = ("", "content/image", "content/video", "content", "image")
EXECUTABLE = re.compile(r"^\s*(?:`{3,}|~{3,})\s*\{[A-Za-z]")
# Shortcodes q2 knows by itself: the others come with an extension.
BUILT_IN = {"include", "embed", "video", "pagebreak", "meta", "var", "env", "kbd", "lipsum", "placeholder",
            "contents", "brand"}


def blank(line):
    content = line.rstrip("\r\n")
    return " " * len(content) + line[len(content):]


def analysed(text):
    """The text with its code blanked out, offsets kept; and the lines of its executable cells."""
    lines = qmd.split_lines(text)
    # A hidden slide is read as the slide it holds.
    lines = [blank(line) if line.strip() in ("<!--", "-->") else line for line in lines]
    spans, cells = [], []
    qmd.classify(lines, 0, spans=spans)
    for kind, first, last in spans:
        # A raw HTML block is part of the slide.
        if kind == "code" and "{=html}" not in lines[first]:
            if EXECUTABLE.match(lines[first]):
                cells += lines[first + 1:last]
            lines[first:last + 1] = [blank(line) for line in lines[first:last + 1]]
    return qmd.INLINE_CODE.sub(lambda found: " " * len(found[0]), "".join(lines)), cells


def occurrences(text, shown=None):
    """[(start, end, path, kind)] of the local references written in the text, in order.

    `shown` is what is searched, offsets being those of the text: all but its code by default.
    """
    shown = analysed(text)[0] if shown is None else shown
    found = {}
    for pattern in [SHORTCODE, *REFERENCE]:
        for match in pattern.finditer(shown):
            group = "quoted" if match.groupdict().get("quoted") else "value"
            value = match[group].strip()
            if not value or re.match(r"^(?:[a-z][a-z0-9+.-]+:|#|//)|^url\(", value, re.I):
                continue
            start = match.start(group) + len(match[group]) - len(match[group].lstrip())
            # A query or an anchor is not part of the file name; a shortcode in the path is.
            path = value if "{{" in value else re.split(r"[?#]", value)[0]
            kind = "link" if pattern is REFERENCE[0] else match.groupdict().get("name") or "embed"
            found.setdefault(start, (start, start + len(path), path, kind))
    result, end = [], 0
    for item in sorted(found.values()):
        if item[0] >= end:
            result.append(item)
            end = item[1]
    return result


def named(text):
    """The paths a text mentions, in its code too: what a render copy may have to hold."""
    return [path for _, _, path, _ in occurrences(text, text)]


def resolve(document, path):
    """The file a reference of this document names, or None."""
    root = project.project_root(document)
    for name in dict.fromkeys((path, unquote(path))):
        candidates = [root / name.lstrip("/")] if name.startswith("/") \
            else [document.parent / folder / name for folder in LOOKUP]
        found = next((item for item in candidates if item.is_file()), None)
        if found:
            return Path(os.path.normpath(found))
    return None


def used(documents):
    """The files the given {document: text} refer to."""
    found = set()
    for document, text in documents.items():
        for _, _, path, _ in occurrences(text):
            target = resolve(Path(document), path)
            if target:
                found.add(str(target.resolve()))
    return found


# What may name a file besides a presentation: fragments, styles, scripts, configuration and data.
TEXTS = {".qmd", ".md", ".yml", ".yaml", ".css", ".scss", ".html", ".js", ".json", ".lua", ".py", ".r",
         ".jl", ".tex"}


def mentioned(roots, copies, replaced, presentations):
    """Those of `copies` that a text of the context holding them names.

    `replaced` holds texts to read in place of the files, `presentations` are read by `used`, and
    a copy naming another goes with it.
    """
    skipped = presentations | set(copies)
    found = set()
    for root in roots:
        wanted = [Path(copy).resolve() for copy in copies if within(Path(copy), root)]
        if not wanted:
            continue
        for directory, folders, files in os.walk(root):
            folders[:] = [name for name in folders if name not in project.RENDER_EXCLUDED]
            for name in files:
                path = Path(directory) / name
                if str(path) in skipped or path.suffix.lower() not in TEXTS:
                    continue
                try:
                    if str(path) not in replaced and path.stat().st_size > 1 << 20:
                        continue
                    text = replaced[str(path)] if str(path) in replaced else project.read(path)
                except (OSError, UnicodeError):
                    continue
                found.update(str(copy) for copy in wanted if names(path, text, copy, root, presentations))
    return found


def names(path, text, copy, root, presentations):
    """Whether something written in `text`, the file at `path`, leads to `copy`.

    Configuration is relative to its own folder. Anything else may also be read from the context, or
    from the presentation that includes or shows it: each of these is tried, to keep rather than lose.
    """
    bases = [path.parent]
    if path.suffix.lower() not in (".yml", ".yaml"):
        bases += [root] + [folder for folder in (Path(item).parent for item in presentations)
                           if copy.is_relative_to(folder)]
    for written in {copy.name, quote(copy.name)}:
        for match in re.finditer(r"[^\s\"'()<>\[\]{}=,:|]*" + re.escape(written), text):
            reference = unquote(match[0])
            candidates = [root / reference.lstrip("/")] if reference.startswith("/") \
                else [base / folder / reference for base in bases
                      for folder in (LOOKUP if "/" not in reference else ("",))]
            if any(os.path.normpath(candidate) == str(copy) for candidate in candidates):
                return True
    return False


def within(path, folder):
    return path.resolve().is_relative_to(folder.resolve())


def looks_like_file(path):
    return re.search(r"\.[A-Za-z0-9]{1,8}$", path) is not None


def configurations(document):
    """[(folder, lines)] of what a document inherits settings from, itself first."""
    lines = project.lines_of(document)
    result = [(document.parent, lines[:qmd.front_matter_end(lines)])]
    for folder in project.context_folders(document):
        result.append((folder, project.lines_of(folder / "_metadata.yml")))
    root = project.project_root(document)
    return result + [(root, project.lines_of(root / "_quarto.yml")),
                     (root, project.lines_of(root / "_variables.yml"))]


def declared(settings):
    """The `resources` declarations: [(folder they are relative to, pattern)]."""
    return [(folder, re.compile(project.glob_pattern(entry.lstrip("/")))) for folder, lines in settings
            for entry in project.yaml_list(lines, "resources") if not entry.startswith("!")]


def covered(path, declarations):
    return any(pattern.fullmatch(Path(os.path.relpath(path, folder)).as_posix())
               for folder, pattern in declarations)


def defines(settings, key):
    return any(re.match(rf"\s*{re.escape(key)}\s*:", line) for _, lines in settings for line in lines)


def extensions(document):
    """{name: version} of the extensions q2 would find for this document."""
    found = {}
    for folder in project.context_folders(document):
        for manifest in sorted((folder / "_extensions").rglob("_extension.yml")):
            version = re.search(r"(?m)^version\s*:\s*[\"']?([\w.-]+)", "\n".join(project.lines_of(manifest)))
            found.setdefault(manifest.parent.name, version[1] if version else "")
    return found


class Plan:
    """What moving or copying chunks of `source` into `destination` takes.

    `choices` maps the files found in the way to "rename" (keep both) or "reuse" (take the one
    there). Nothing is written: `copies`, `declaration` and the rewritten chunks say what to.
    """

    def __init__(self, source, destination, levels=(2, 2), boundary=None, choices=None):
        self.source, self.destination = Path(source), Path(destination)
        self.source_root = project.project_root(self.source)
        self.destination_root = project.project_root(self.destination)
        self.boundary = Path(boundary) if boundary else self.destination_root
        self.levels, self.choices = levels, choices or {}
        self.copies = {}            # target -> source
        self.declare = []
        self.conflicts = []         # [{key, name, reference}], to be chosen by the author
        self.refusals = []
        self.missing = []
        self.notes = []
        self.placed = {}            # (origin, wanted) -> target
        self.read = set()           # included files already followed
        self.settings = configurations(self.source)
        self.destination_settings = configurations(self.destination)

    @staticmethod
    def add(items, value):
        if value not in items:
            items.append(value)

    # --- One chunk -------------------------------------------------------------------------------

    def rewrite(self, chunk):
        """The chunk as it is to be written in the destination."""
        self.check_context(chunk)
        if self.source.parent == self.destination.parent:
            return chunk
        pieces, at = [], 0
        for start, end, path, kind in occurrences(chunk):
            written = self.follow(path, kind, self.source.parent, self.destination.parent)
            if written != path:
                pieces += [chunk[at:start], written]
                at = end
        _, cells = analysed(chunk)
        for name in re.findall(r"[\"']([^\"'\n]+\.[A-Za-z0-9]{1,8})[\"']", "".join(cells)):
            if (self.source.parent / name).is_file() and not (self.destination.parent / name).is_file():
                self.add(self.notes, f"Code reads {name}, which was not copied.")
        return "".join(pieces) + chunk[at:]

    def check_context(self, chunk):
        source, destination = self.levels
        if source != destination:
            shape = lambda level: [(node.kind, node.marker) for node in qmd.parse(chunk, level).root.walk()]
            if shape(source) != shape(destination):
                self.add(self.refusals, f"The presentations do not cut slides at the same heading level "
                         f"({source} and {destination}): the structure would change.")
        if self.source.parent == self.destination.parent:
            return
        shown, _ = analysed(chunk)
        here, there = extensions(self.source), extensions(self.destination)
        if re.search(r"(?m)^\s*:{3,}|\{\{<|\]\{", shown):
            absent = sorted(set(here) - set(there))
            differing = sorted(name for name in set(here) & set(there) if here[name] != there[name])
            if absent:
                self.add(self.notes, "The destination lacks the extension(s) " + ", ".join(absent) + ".")
            if differing:
                self.add(self.notes, "Different versions of the extension(s) " + ", ".join(differing) + ".")
        for name in re.findall(r"(?<!\{)\{\{<\s*([\w-]+)", shown):
            if name not in BUILT_IN and not there and here:
                self.add(self.notes, f"The shortcode {name} has no extension in the destination.")
        for name, key in re.findall(r"(?<!\{)\{\{<\s*(meta|var)\s+([\w-]+)", shown):
            if defines(self.settings, key) and not defines(self.destination_settings, key):
                self.add(self.notes, f"The destination does not define “{key}” ({name} shortcode).")
        if re.search(r"\[-?@[\w:-]+", shown) and defines(self.settings, "bibliography") \
                and not defines(self.destination_settings, "bibliography"):
            self.add(self.notes, "The destination has no bibliography for the citations.")
        for note in set(re.findall(r"\[\^([^\]\s]+)\](?!:)", shown)):
            if not re.search(rf"(?m)^\[\^{re.escape(note)}\]:", shown):
                self.add(self.notes, f"The footnote {note} is defined outside what was transferred.")

    # --- One reference ---------------------------------------------------------------------------

    def follow(self, path, kind, base, target_base):
        """Plan the file `path` names from `base`; return the path to write from `target_base`."""
        if "{{" in path or "${" in path:
            self.add(self.missing, path)
            return path
        rooted = path.startswith("/")
        name = next((item for item in (path, unquote(path))
                     if rooted and (self.source_root / item.lstrip("/")).is_file()
                     or not rooted and any((base / folder / item).is_file() for folder in LOOKUP)), None)
        if name is None:
            if kind == "include":
                self.add(self.refusals, f"The included file {path} cannot be found.")
            elif looks_like_file(path) and not (rooted and Path(path).exists()):
                self.add(self.missing, path)
            return path
        if kind == "link" and name.endswith((".qmd", ".md")):
            self.add(self.notes, f"The link to {name} was left as written.")
            return path
        if rooted:
            origin = self.source_root / name.lstrip("/")
            direct = wanted = self.destination_root / name.lstrip("/")
            folder = ""
        else:
            folder = next(item for item in LOOKUP if (base / item / name).is_file())
            origin = base / folder / name
            direct = wanted = Path(os.path.normpath(target_base / folder / name))
        origin = Path(os.path.normpath(origin))
        # Both presentations reach the very same file: a shared folder.
        if direct.is_file() and direct.samefile(origin):
            return path
        preserved = rooted or within(wanted, self.destination_root)
        if not preserved:
            parts = [part for part in Path(name).parts if part not in ("..", ".")]
            inner = parts if parts[:1] == ["content"] else ["content", origin.name]
            wanted = target_base.joinpath(*inner)
        # A bare name is looked up: a file met first would stand in for the one brought.
        if folder and preserved:
            shadow = next((target_base / item / name for item in LOOKUP[:LOOKUP.index(folder)]
                           if (target_base / item / name).is_file()), None)
            wanted = shadow or wanted
        target = self.place(origin, wanted, path)
        if kind == "include":
            self.follow_included(origin, target, base, target_base)
        if covered(origin, declared(self.settings)):
            self.declare.append(target)
        if preserved and target == direct:
            return path
        if rooted:
            return "/" + Path(os.path.relpath(target, self.destination_root)).as_posix()
        if preserved and target.parent == direct.parent:
            return path.rsplit("/", 1)[0] + "/" + target.name if "/" in path else target.name
        return Path(os.path.relpath(target, target_base)).as_posix()

    def place(self, origin, wanted, reference):
        """Where `origin` goes, `wanted` if it can: never over a different file."""
        if (origin, wanted) in self.placed:
            return self.placed[origin, wanted]
        if not within(wanted, self.destination_root) and not within(wanted, self.boundary):
            self.add(self.refusals, f"{reference} would be written outside the project.")
            return wanted

        def taken(path):
            if path in self.copies:
                return not filecmp.cmp(self.copies[path], origin, shallow=False)
            return path.exists() and not (path.is_file() and filecmp.cmp(path, origin, shallow=False))

        target = wanted
        if taken(wanted):
            choice = self.choices.get(str(wanted))
            if choice == "rename":
                target = project.free_path(wanted, origin, self.copies)
            elif choice != "reuse" or not (wanted.is_file() or wanted in self.copies):
                self.add(self.conflicts, {"key": str(wanted), "reference": reference,
                                          "name": Path(os.path.relpath(wanted, self.boundary)).as_posix()})
                return wanted
        if not target.exists():
            self.copies.setdefault(target, origin)
        self.placed[origin, wanted] = target
        return target

    def follow_included(self, origin, target, base, target_base):
        """What an included file needs. It is copied as written: nothing in it can be renamed."""
        if (origin, target) in self.read:
            return
        self.read.add((origin, target))
        try:
            text = project.read(origin)
        except (OSError, UnicodeError):
            self.add(self.refusals, f"The included file {origin.name} cannot be read.")
            return
        self.check_context(text)
        for _, _, path, kind in occurrences(text):
            # Relative to the presentation, else to the file itself.
            beside = not any((base / folder / path).is_file() for folder in LOOKUP) \
                and (origin.parent / path).is_file()
            written = self.follow(path, kind, origin.parent if beside else base,
                                  target.parent if beside else target_base)
            if written != path:
                self.add(self.refusals, f"{origin.name} is included and names {path}, which would have "
                         "to be renamed in it.")

    # --- The whole -------------------------------------------------------------------------------

    def declaration(self):
        """(file, entries to add) declaring the copies the destination must list, or None.

        The list goes where the destination keeps one: the _metadata.yml beside it, else its
        _quarto.yml, the entries being relative to the folder of that file.
        """
        present = declared(self.destination_settings)
        wanted = [path for path in self.declare if not covered(path, present)]
        if not wanted:
            return None
        configuration = self.destination.parent / "_metadata.yml"
        if project.yaml_list(project.lines_of(configuration), "resources") \
                and all(path.is_relative_to(self.destination.parent) for path in wanted):
            folder = self.destination.parent
        else:
            folder = self.destination_root
            configuration = folder / "_quarto.yml"
        entries = sorted({Path(os.path.relpath(path, folder)).as_posix() for path in wanted})
        if not configuration.is_file():
            self.add(self.notes, "Declare as resources by hand: " + ", ".join(entries[:4]) + ".")
            return None
        return str(configuration), entries

    def report(self):
        messages = []
        if self.copies:
            messages.append(f"{len(self.copies)} resource(s) copied.")
        if self.missing:
            messages.append("Unresolved, check by hand: " + ", ".join(self.missing[:4]) + ".")
        return " ".join(messages + self.notes[:4])
