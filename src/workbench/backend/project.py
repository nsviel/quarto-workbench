"""Course discovery, guarded writes, edit history and resource dependencies."""

import filecmp
import os
from pathlib import Path
import re
import shutil
import tempfile
import time

from qmd import EditError

# Generated or private folders never listed, mirrored or searched.
EXCLUDED = {".git", ".quarto", ".venv", "venv", "__pycache__", "node_modules", "dist", "_output",
            "_site", "_freeze", "_extensions", "archive", "Archive"}
RENDER_EXCLUDED = {".git", ".quarto", ".venv", "venv", "__pycache__", "node_modules", "dist",
                   "_output", "_site", "_qwb"}
MEDIA = {
    "image": {".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".avif"},
    "video": {".mp4", ".webm", ".mov", ".mkv", ".ogv"},
    "audio": {".mp3", ".ogg", ".wav", ".m4a", ".flac"},
}


def media_kind(path):
    suffix = Path(path).suffix.lower()
    return next((kind for kind, suffixes in MEDIA.items() if suffix in suffixes), "file")


def documents(course, limit=None):
    found = []
    for directory, names, files in os.walk(course):
        names[:] = sorted(name for name in names if name not in EXCLUDED and not name.startswith("."))
        found += [Path(directory) / name for name in sorted(files)
                  if name.endswith(".qmd") and not name.startswith((".", "_"))]
        if limit and len(found) > limit:
            break
    return sorted(found, key=lambda path: natural(str(path.relative_to(course))))


def natural(text):
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"(\d+)", text)]


def label(course, document):
    """CM/CM1/fr/index.qmd reads "CM1 · fr"."""
    parts = list(document.relative_to(course).parts)
    if parts[-1] == "index.qmd":
        parts = parts[:-1] or [document.stem]
    else:
        parts[-1] = document.stem
    if len(parts) > 1 and parts[0] == "CM":
        parts = parts[1:]
    return " · ".join(parts)


def presentation_label(course, root):
    """How a presentation, the documents sharing a Quarto root, is named in its project."""
    if root == course or not root.is_relative_to(course):
        return root.name
    parts = list(root.relative_to(course).parts)
    if len(parts) > 1 and parts[0] == "CM":
        parts = parts[1:]
    return " · ".join(parts)


def project_root(document):
    """Folder of the nearest _quarto.yml, else the folder of the document."""
    for directory in document.parents:
        if (directory / "_quarto.yml").is_file():
            return directory
        if (directory / ".git").exists() or directory == Path.home():
            break
    return document.parent


def slide_level(document):
    """The level the project sets for its slides; a document may set its own."""
    try:
        found = re.search(r"(?m)^\s*slide-level\s*:\s*(\d)\b",
                          read(project_root(document) / "_quarto.yml"))
    except (OSError, UnicodeError):
        return 2
    return int(found[1]) if found else 2


# --- Files ---------------------------------------------------------------------------------------

def read(path):
    # Keep CRLF and a BOM exactly as written.
    return Path(path).read_bytes().decode("utf-8")


def write(path, text, expected=None):
    """Replace a file atomically, refusing when it no longer holds the expected text."""
    path = Path(path).resolve()
    if expected is not None and read(path) != expected:
        raise EditError("The file changed on disk; nothing was overwritten.")
    mode = path.stat().st_mode & 0o7777 if path.exists() else 0o644
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(text.encode("utf-8"))
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
        folder = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(folder)
        finally:
            os.close(folder)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def recover(directory, path, text):
    """Keep a copy of text that could not be saved."""
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    stamp = f"{time.strftime('%Y%m%d-%H%M%S')}-{path.parent.name}"
    descriptor, target = tempfile.mkstemp(dir=directory, prefix=f"{stamp}-", suffix=f"-{path.name}")
    with os.fdopen(descriptor, "w", encoding="utf-8", newline="") as stream:
        stream.write(text)
        stream.flush()
        os.fsync(stream.fileno())
    return Path(target)


def commit(changes):
    """changes maps a path to (before, after). Every file is written or none keeps its change.

    The files that gain text are written first: should the process die in between, what moves from
    one document to another is found twice, never nowhere.
    """
    for path, (before, _) in changes.items():
        if read(path) != before:
            raise EditError("The file changed on disk; nothing was overwritten.")
    written = []
    try:
        for path, (before, after) in sorted(changes.items(),
                                            key=lambda item: len(item[1][0]) - len(item[1][1])):
            write(path, after, expected=before)
            written.append(path)
    except BaseException:
        for path in reversed(written):
            write(path, changes[path][0], expected=changes[path][1])
        raise


class History:
    """Undo and redo over whole files, shared by typing and structural edits."""

    def __init__(self, limit=200):
        self.limit = limit
        self.done = []
        self.undone = []

    def apply(self, changes, label, merge=""):
        """changes maps a path to (before, after). Writes every file or none."""
        changes = {path: pair for path, pair in changes.items() if pair[0] != pair[1]}
        if not changes:
            return
        commit(changes)
        now = time.monotonic()
        last = self.done[-1] if self.done else None
        # One entry per burst of typing in the same place.
        if merge and last and last["merge"] == merge and now - last["time"] < 3 \
                and set(last["changes"]) == set(changes) \
                and all(last["changes"][path][1] == changes[path][0] for path in changes):
            last["changes"] = {path: (last["changes"][path][0], changes[path][1]) for path in changes}
            last["time"] = now
        else:
            self.done.append({"changes": changes, "label": label, "merge": merge, "time": now})
            del self.done[:-self.limit]
        self.undone.clear()

    def step(self, redo=False):
        source, target = (self.undone, self.done) if redo else (self.done, self.undone)
        if not source:
            raise EditError("Nothing to redo." if redo else "Nothing to undo.")
        entry = source[-1]
        changes = entry["changes"] if redo else \
            {path: (after, before) for path, (before, after) in entry["changes"].items()}
        try:
            commit(changes)
        except EditError:
            raise EditError("This step is older than a change made outside the application.")
        source.pop()
        entry["merge"] = ""
        target.append(entry)
        return entry

    def forget(self, path):
        self.done = [entry for entry in self.done if path not in entry["changes"]]
        self.undone = [entry for entry in self.undone if path not in entry["changes"]]


# --- Resources -----------------------------------------------------------------------------------

def resource_tree(directory, limit=2000):
    count = 0

    def visit(folder):
        nonlocal count
        result = []
        try:
            entries = sorted(folder.iterdir(), key=lambda item: (item.is_file(), natural(item.name)))
        except OSError:
            return result
        for entry in entries:
            if entry.name.startswith(".") or entry.name in EXCLUDED or count >= limit:
                continue
            count += 1
            if entry.is_dir():
                result.append({"name": entry.name, "path": str(entry), "kind": "directory",
                               "children": visit(entry)})
            else:
                try:
                    status = entry.stat()
                    size, modified = status.st_size, status.st_mtime_ns // 1_000_000
                except OSError:
                    size, modified = -1, 0
                result.append({"name": entry.name, "path": str(entry), "kind": media_kind(entry),
                               "size": size, "modified": modified})
        return result

    return visit(directory) if directory.is_dir() else []


def markup(document, resource):
    """Markdown inserted for a resource dropped into a document."""
    relative = os.path.relpath(resource, document.parent)
    name = Path(resource).stem.replace("_", " ").replace("-", " ")
    kind = media_kind(resource)
    spaced = f"<{relative}>" if " " in relative else relative
    if kind == "image":
        # Without a width, a drawing that declares no size does not show on a slide.
        return f"![]({spaced}){{width=100%}}"
    if kind == "video":
        return "{{< video " + (f'"{relative}"' if " " in relative else relative) + " >}}"
    if kind == "audio":
        return f'<audio controls src="{relative}"></audio>'
    return f"[{name}]({spaced})"


def free_path(target, source, planned=()):
    """A destination that either does not exist or already holds the same content.

    `planned` maps the destinations about to be written to their sources.
    """
    def taken(path):
        if path in planned:
            return not filecmp.cmp(planned[path], source, shallow=False)
        return path.exists() and not (path.is_file() and filecmp.cmp(path, source, shallow=False))

    candidate, number = target, 2
    while taken(candidate):
        candidate = target.with_name(f"{target.stem}-{number}{target.suffix}")
        number += 1
    return candidate


def import_files(files, directory):
    directory.mkdir(parents=True, exist_ok=True)
    result = []
    for name in files:
        source = Path(name)
        if not source.is_file():
            raise EditError(f"{source.name} is not a file.")
        target = free_path(directory / source.name, source)
        if not target.exists():
            shutil.copy2(source, target)
        result.append(str(target))
    return result


REFERENCE = [
    re.compile(r"!?\[[^\]\n]*\]\(\s*<?([^)>\n]+?)>?(?:\s+\"[^\"]*\")?\s*\)"),
    re.compile(r"(?:image|video|src|poster|data-background-image|data-background-video|data-background|"
               r"background-image|background-video)\s*=\s*\"([^\"\n]+)\""),
    re.compile(r"(?:image|video|background-image|background-video)=([^\s\"'{}]+)"),
    re.compile(r"url\(\s*['\"]?([^'\")\n]+)['\"]?\s*\)"),
    re.compile(r"\{\{<\s*(?:video|include|embed)\s+\"?([^\s\">]+)"),
]
# Where the course extensions look up a bare file name such as {image=scale.svg}.
LOOKUP = ("", "content/image", "content/video", "content", "image")


def references(chunk):
    found = []
    for pattern in REFERENCE:
        for match in pattern.finditer(chunk):
            value = match[1].strip()
            if value and not re.match(r"^(?:[a-z][a-z0-9+.-]*:|#|/)", value, re.I) and value not in found:
                found.append(value)
    return found


def declared_resources(configuration):
    if not configuration.is_file():
        return []
    lines = read(configuration).splitlines()
    result, inside = [], False
    for line in lines:
        if re.match(r"^\s*resources\s*:", line):
            inside = True
        elif inside:
            item = re.match(r"^\s*-\s*['\"]?(.+?)['\"]?\s*$", line)
            if item:
                result.append(item[1])
            elif line.strip() and not line.lstrip().startswith("#"):
                break
    return result


def declare_resources(text, entries):
    """Append entries to the resources list of a _quarto.yml, keeping the rest as written."""
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    start = next((i for i, line in enumerate(lines) if re.match(r"^(\s*)resources\s*:\s*$", line)), None)
    if start is None:
        nested = any(re.match(r"^\s+resources\s*:", line) or re.match(r"^resources\s*:\s*\S", line)
                     for line in lines)
        if nested:
            raise EditError("Add the copied resources to _quarto.yml by hand; its list has an unusual form.")
        return "".join(lines) + "resources:\n" + "".join(f"  - {entry}\n" for entry in entries)
    end, indent = start + 1, "  "
    for index in range(start + 1, len(lines)):
        item = re.match(r"^(\s*)-\s", lines[index])
        if item:
            end, indent = index + 1, item[1]
        elif lines[index].strip() and not lines[index].lstrip().startswith("#"):
            break
    lines[end:end] = [f"{indent}- {entry}\n" for entry in entries]
    return "".join(lines)


class Dependencies:
    """Files a chunk needs when it moves to a document of another folder."""

    def __init__(self, source, destination):
        self.source, self.destination = Path(source), Path(destination)
        self.source_root, self.destination_root = project_root(self.source), project_root(self.destination)
        self.copies = {}            # target -> source
        self.declare = []
        self.missing = []
        self.declared = set(declared_resources(self.source_root / "_quarto.yml"))

    def rewrite(self, chunk):
        if self.source.parent == self.destination.parent:
            return chunk
        for reference in references(chunk):
            path = reference.split("#")[0].split("?")[0]
            origin = next((self.source.parent / folder / path for folder in LOOKUP
                           if (self.source.parent / folder / path).is_file()), None)
            if origin is None:
                self.missing.append(reference)
                continue
            relative = os.path.normpath(os.path.relpath(origin, self.source.parent))
            inside = not relative.startswith("..")
            wanted = self.destination.parent / (relative if inside else Path("content") / origin.name)
            target = next((item for item, source in self.copies.items() if source == origin), None) \
                or free_path(wanted, origin, self.copies)
            self.copies[target] = origin
            # Keep the way it was written when it still resolves; rename only the file name.
            if target.name != origin.name or not inside:
                replacement = path.rsplit("/", 1)[0] + "/" + target.name \
                    if "/" in path and inside else \
                    (target.name if inside else os.path.relpath(target, self.destination.parent))
                chunk = re.sub(rf"(?<=[(=\"'<\s]){re.escape(path)}(?=[\s)\"'>}}?#])",
                               lambda _: replacement, chunk)
            declared = os.path.relpath(origin, self.source_root)
            if declared in self.declared:
                self.declare.append(os.path.relpath(target, self.destination_root))
        return chunk

    def copy(self):
        created = []
        for target, origin in self.copies.items():
            if not target.exists():
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(origin, target)
                created.append(str(target))
        return created

    def configuration(self):
        """(path, before, after) of the destination _quarto.yml when resources must be declared."""
        path = self.destination_root / "_quarto.yml"
        if not path.is_file():
            return None
        present = set(declared_resources(path))
        entries = sorted({entry for entry in self.declare if entry not in present})
        if not entries:
            return None
        before = read(path)
        return str(path), before, declare_resources(before, entries)
