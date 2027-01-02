"""Presentation discovery, Quarto contexts, guarded writes and edit history."""

import ctypes
import fcntl
import filecmp
import functools
import hashlib
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import uuid

from qmd import EditError, front_matter_end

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


def documents(course, limit=None, folders=None):
    """The .qmd files of a folder; `folders`, when given, receives those searched."""
    found = []
    for directory, names, files in os.walk(course):
        # Quarto renders nothing under a name starting with "_" or ".".
        names[:] = sorted(name for name in names if name not in EXCLUDED and not name.startswith((".", "_")))
        if folders is not None:
            folders.append(directory)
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
        parts = parts[:-1] or [course.name]
    else:
        parts[-1] = document.stem
    if len(parts) > 1 and parts[0] == "CM":
        parts = parts[1:]
    return " · ".join(parts)


def declared_title(folder):
    """The title of the project in _quarto.yml: `project.title`, else a `title` at the top, else ""."""
    lines = lines_of(folder / "_quarto.yml")
    project = block_of(lines, "project")
    for block, indent in ((project[1] if project else [], r"[ \t]+"), (lines, "")):
        for line in block:
            found = re.match(rf"^{indent}title\s*:\s*(.+?)(?:\s+#.*)?\s*$", line)
            if found:
                return found[1].strip().strip("\"'")
    return ""


def course_title(course, documents):
    """What the opened folder is called: its own title, else the one its presentations share."""
    title = declared_title(course)
    if title:
        return title
    titles = {declared_title(project_root(path)) for path in documents}
    return titles.pop() if len(titles) == 1 else ""


def project_root(document):
    """The Quarto context of a document: the folder of the nearest _quarto.yml, else its own."""
    for directory in document.parents:
        if (directory / "_quarto.yml").is_file():
            return directory
        if (directory / ".git").exists() or directory == Path.home():
            break
    return document.parent


def above(folder):
    """The folders that may hold the configuration of a project opened below them."""
    found = []
    for directory in folder.parents:
        if (folder / ".git").exists() or folder == Path.home():
            break
        found.append(directory)
        folder = directory
    return found


def context_folders(document):
    """The folders from the document up to its Quarto context, the nearest first."""
    root, folders = project_root(document), []
    for folder in document.parents:
        folders.append(folder)
        if folder == root:
            break
    return folders


def slide_level(document):
    """The level the project sets for its slides; a document may set its own."""
    try:
        found = re.search(r"(?m)^\s*slide-level\s*:\s*(\d)\b",
                          read(project_root(document) / "_quarto.yml"))
    except (OSError, UnicodeError):
        return 2
    return int(found[1]) if found else 2


# --- Presentations -------------------------------------------------------------------------------
# A presentation is a .qmd that q2 renders on its own as Reveal.js slides. Only the few YAML keys
# that decide it are read, as written; no YAML library.

def front_matter(text):
    lines = text.splitlines()
    return lines[:front_matter_end(lines)]


def front_title(lines, keys=("title", "pagetitle")):
    """The title a front matter gives: `title`, else `pagetitle`, "" without any."""
    for key in keys:
        for line in lines:
            found = re.match(rf"{key}\s*:\s*(.+?)(?:\s+#.*)?\s*$", line)
            if found and found[1].strip("\"'"):
                return found[1].strip("\"'")
    return ""


def block_of(lines, key, indented=False):
    """(inline value, lines nested under it) of the first `key:`, or None."""
    indent = r"\s*" if indented else ""
    for index, line in enumerate(lines):
        found = re.match(rf"({indent}){key}\s*:\s*(.*?)\s*$", line)
        if not found:
            continue
        nested = []
        for following in lines[index + 1:]:
            content = following.strip()
            if not content or content.startswith("#"):
                continue
            depth = len(following) - len(following.lstrip())
            if depth < len(found[1]) or depth == len(found[1]) and not content.startswith("-"):
                break
            nested.append(following)
        return re.sub(r"(^|\s+)#.*$", "", found[2]), nested
    return None


def yaml_list(lines, key):
    block = block_of(lines, key, indented=True)
    if block is None:
        return []
    inline, nested = block
    items = inline.strip("[]").split(",") if inline else \
        [line.strip()[1:] for line in nested if line.strip().startswith("-")]
    return [item.strip().strip("\"'") for item in items if item.strip()]


def first_format(lines, indented=False):
    """The format q2 renders, the first declared, or None when these lines declare none."""
    block = block_of(lines, "format", indented)
    if block is None:
        return None
    inline, nested = block
    value = inline or (nested[0].strip().removeprefix("-") if nested else "")
    found = re.search(r"[A-Za-z][\w-]*", value)
    return found[0] if found else None


def is_slides(name):
    return name == "revealjs" or name.endswith("-revealjs")


def lines_of(path):
    try:
        return read(path).splitlines()
    except (OSError, UnicodeError):
        return []


def context(root):
    """What _quarto.yml says of a project: the format its documents inherit and what it renders."""
    lines = lines_of(root / "_quarto.yml")
    inherited = first_format(lines)
    if inherited is None:
        # A project type of an extension may set the format for every document.
        project = block_of(lines, "project")
        kind = block_of(project[1], "type", indented=True) if project else None
        if kind:
            for extension in sorted((root / "_extensions").rglob("_extension.yml")):
                if extension.parent.name == kind[0].strip("\"'"):
                    inherited = first_format(lines_of(extension), indented=True)
                    break
    project = block_of(lines, "project")
    return inherited, yaml_list(project[1], "render") if project else []


def output_folder(root):
    """`project.output-dir` as a folder inside the project, "" without one."""
    project = block_of(lines_of(root / "_quarto.yml"), "project")
    found = block_of(project[1], "output-dir", indented=True) if project else None
    name = os.path.normpath(found[0].strip("\"'")) if found and found[0] else "."
    return "" if name == "." or name.startswith(("..", "/")) else name


def glob_pattern(glob):
    parts = re.split(r"(\*\*/|\*\*|\*|\?)", glob.removeprefix("./").strip("/"))
    wild = {"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*", "?": "[^/]"}
    # A folder named in the list stands for all it holds.
    return "".join(wild.get(part, re.escape(part)) for part in parts) + "(?:/.*)?"


def rendered_by(render, relative):
    """Whether `project.render` lets q2 render this file: it refuses the others."""
    matches = lambda glob: re.fullmatch(glob_pattern(glob), relative) is not None
    wanted = [glob for glob in render if not glob.startswith("!")]
    if any(matches(glob[1:]) for glob in render if glob.startswith("!")):
        return False
    return not wanted or any(matches(glob) for glob in wanted)


INCLUDE = re.compile(r"(?<!\{)\{\{<\s*include\s+(?:\"([^\"]+)\"|([^\s\">]+))")


def presentations(documents):
    """The documents that are presentations; the others are fragments or plain documents.

    The format a document declares decides. Without one it takes that of its folders, then of its
    project, unless it is a fragment, included by another, or documentation.
    """
    settings = functools.cache(context)
    texts, included = {}, set()

    def includes(document, text):
        """Note what `document` includes, and what that includes in turn."""
        for quoted, bare in INCLUDE.findall(text):
            name = quoted or bare
            base = project_root(document) if name.startswith("/") else document.parent
            target = (base / name.lstrip("/")).resolve()
            if target not in included:
                included.add(target)
                # A fragment may be named so as not to be listed: it is read all the same.
                try:
                    includes(target, read(target))
                except (OSError, UnicodeError):
                    pass

    for document in documents:
        try:
            texts[document] = read(document)
        except (OSError, UnicodeError):
            continue
        includes(document, texts[document])

    def presents(document):
        if document not in texts:
            return True             # listed, so that reading it reports what is wrong
        root = project_root(document)
        inherited, render = settings(root)
        if not rendered_by(render, document.relative_to(root).as_posix()):
            return False
        name = first_format(front_matter(texts[document]))
        if name is None:
            if document.resolve() in included or documentation(document.relative_to(root)):
                return False
            for folder in context_folders(document):
                name = first_format(lines_of(folder / "_metadata.yml"))
                if name is not None:
                    break
            else:
                name = inherited
        return name is not None and is_slides(name)

    return [document for document in documents if presents(document)]


def documentation(relative):
    """Whether this is by its place or name a text about the project rather than one of its decks."""
    return relative.stem.upper() in ("README", "CHANGELOG") or \
        any(part in ("doc", "docs") for part in relative.parts[:-1])


# --- Files ---------------------------------------------------------------------------------------

def read(path):
    # Keep CRLF and a BOM exactly as written.
    return Path(path).read_bytes().decode("utf-8")


class DurabilityError(EditError):
    """The mutation happened, but its directory entry may not survive a crash."""


class RecoveryRequired(EditError):
    """Rollback stopped before it could safely remove recovery copies."""


def sync_directory(path):
    folder = os.open(path, os.O_RDONLY)
    try:
        os.fsync(folder)
    finally:
        os.close(folder)


def exchange(directory, temporary, name):
    """Atomically publish and capture the actual displaced file on Linux."""
    rename_at(directory, temporary, name, 2)


def rename_at(directory, source, destination, flags):
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renameat2(directory, os.fsencode(source), directory, os.fsencode(destination), flags):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), destination)


def file_identity(info):
    return info.st_dev, info.st_ino, info.st_ctime_ns


def rollback_write(directory, path, temporary, expected, owner):
    # Capture the actual occupant before publishing the before image. An
    # independent writer may replace the name even while we hold the lock.
    aside = f".qwb-write-{uuid.uuid4().hex}.tmp"
    captured = Path(f"/proc/self/fd/{directory}") / aside
    try:
        rename_at(directory, path.name, aside, 1)
        os.fsync(directory)
        if (captured.is_symlink() or not captured.is_file()
                or file_identity(captured.stat())[:2] != owner[:2]
                or captured.read_bytes() != expected.encode("utf-8")):
            os.link(aside, path.name, src_dir_fd=directory, dst_dir_fd=directory,
                    follow_symlinks=False)
            os.fsync(directory)
            raise EditError("A different revision occupied the rollback target.")
        os.link(temporary, path.name, src_dir_fd=directory, dst_dir_fd=directory)
        os.fsync(directory)
        os.unlink(aside, dir_fd=directory)
    except BaseException as error:
        raise RecoveryRequired(f"Rollback interrupted or conflicted at {path}. "
                               f"Inspect {path.parent / aside} and {path.parent / temporary}.") from error


def write(path, text, expected=None, *, publication=None, owner=None):
    """Publish exclusively or exchange, keeping unexpected displaced bytes."""
    path = Path(path).absolute()
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    temporary = f".qwb-write-{uuid.uuid4().hex}.tmp"
    preserve = False
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        pinned = Path(f"/proc/self/fd/{directory}")
        target = pinned / path.name
        if expected is not None and (target.is_symlink() or read(target) != expected):
            raise EditError("The file changed on disk; nothing was overwritten.")
        if owner is not None and file_identity(target.lstat()) != owner:
            raise EditError(f"Publication ownership changed at {path}.")
        mode = target.stat().st_mode & 0o777 if expected is not None else 0o644
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode,
                             dir_fd=directory)
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(text.encode("utf-8"))
            stream.flush()
            os.fsync(stream.fileno())
        if owner is not None:
            preserve = True
            rollback_write(directory, path, temporary, expected, owner)
        elif expected is None:
            os.link(temporary, path.name, src_dir_fd=directory, dst_dir_fd=directory)
        else:
            preserve = True
            staged = (pinned / temporary).stat()
            try:
                exchange(directory, temporary, path.name)
            except BaseException as error:
                raise RecoveryRequired(f"Publication uncertain at {path}. Inspect "
                                       f"{path.parent / temporary}.") from error
            displaced = pinned / temporary
            if (displaced.is_symlink() or not displaced.is_file()
                    or displaced.read_bytes() != expected.encode("utf-8")):
                os.fsync(directory)
                raise RecoveryRequired(f"Concurrent replacement at {path}. "
                                       f"Displaced revision preserved at {path.parent / temporary}.")
            published = target.lstat()
            if file_identity(published)[:2] != file_identity(staged)[:2]:
                os.fsync(directory)
                raise RecoveryRequired(f"Publication replaced at {path}. Inspect {path.parent / temporary}.")
            if publication is not None:
                publication.append(file_identity(published))
        try:
            sync_directory(pinned)
        except (OSError, KeyboardInterrupt) as error:
            raise DurabilityError(f"{path} was replaced but durability is uncertain: {error}") from error
        preserve = False
    finally:
        try:
            if not preserve:
                try:
                    os.unlink(temporary, dir_fd=directory)
                except FileNotFoundError:
                    pass
        finally:
            os.close(directory)


def recovery_directory(directory, create=False):
    """Open every component without following links."""
    directory = Path(directory).absolute()
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    descriptor = os.open("/", flags)
    try:
        for part in directory.parts[1:]:
            if create:
                try:
                    os.mkdir(part, mode=0o700, dir_fd=descriptor)
                except FileExistsError:
                    pass
                else:
                    os.fsync(descriptor)
            child = os.open(part, flags, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = child
        return descriptor
    except BaseException:
        os.close(descriptor)
        raise


def recovery_fallback(course):
    import app_paths
    identity = hashlib.sha256(os.fsencode(Path(course).absolute())).hexdigest()
    return app_paths.state_dir() / "quickshell/workbench/transaction-recovery" / identity


def recover(directory, path, text):
    """Keep a synced copy in a verified directory."""
    descriptor = recovery_directory(directory, create=True)
    name = f"{uuid.uuid4().hex}-{path.name}"
    try:
        def verify():
            current = recovery_directory(directory)
            try:
                if not os.path.samestat(os.fstat(descriptor), os.fstat(current)):
                    raise OSError(f"Recovery directory replaced: {directory}")
            finally:
                os.close(current)

        verify()
        target = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=descriptor)
        with os.fdopen(target, "wb") as stream:
            stream.write(text.encode("utf-8"))
            stream.flush()
            os.fsync(stream.fileno())
        os.fsync(descriptor)
        verify()
        return Path(directory) / name
    finally:
        os.close(descriptor)


def digest(path):
    with open(path, "rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def create(target, source):
    """Copy `source` to a file that does not exist; return the folders made for it, deepest first."""
    made = []
    for folder in target.parents:
        if folder.exists():
            break
        made.append(folder)
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(dir=target.parent, prefix=".qwb-copy-", suffix=".tmp")
    try:
        with os.fdopen(descriptor, "wb") as copy, open(source, "rb") as stream:
            shutil.copyfileobj(stream, copy)
            copy.flush()
            shutil.copystat(source, temporary)
            os.fsync(copy.fileno())
        try:
            os.link(temporary, target)
        except FileExistsError as error:
            raise EditError(f"{target.name} appeared meanwhile; nothing was changed.") from error
        sync_directory(target.parent)
        for folder in made:
            sync_directory(folder.parent)
    finally:
        os.unlink(temporary)
    return made


def remove_empty(folders):
    for folder in folders:
        try:
            folder.rmdir()
        except OSError:
            break


def commit(changes, create_files=None, remove_files=None, *, course=None, recovery=None, owners=None):
    """Sync copies before text, then retire unused resources.

    Roll back in reverse order on a reported failure. Stop rollback if an
    earlier state cannot be restored durably. Multi-file changes are not
    atomic across process or machine failure.
    """
    create_files, remove_files = create_files or {}, remove_files or {}
    owners = owners or {}
    for path, (before, _) in changes.items():
        if read(path) != before:
            raise EditError("The file changed on disk; nothing was overwritten.")
    made, written, removed = {}, {}, []
    snapshots = []
    if len(changes) > 1 or recovery:
        for path, (before, _) in changes.items():
            path = Path(path)
            try:
                snapshots.append(recover(recovery or path.parent / ".qwb-recovery", path, before))
            except OSError as error:
                fallback = recovery_fallback(course or path.parent)
                copies = [recover(fallback, Path(doc), original)
                          for doc, (original, _) in changes.items()]
                raise RecoveryRequired(f"Unsafe recovery directory for {path}: {error}. "
                                       f"Before images preserved at {copies}.") from error
    try:
        for target, source in create_files.items():
            made[target] = create(Path(target), source)
        for path, (before, after) in sorted(changes.items(),
                                            key=lambda item: len(item[1][0]) - len(item[1][1])):
            receipt = written[path] = []
            write(path, after, expected=before, publication=receipt, owner=owners.get(path))
        for target, aside in remove_files.items():
            Path(aside).unlink()
            create(Path(aside), target)
            Path(target).unlink()
            removed.append(target)
            try:
                sync_directory(Path(target).parent)
            except (OSError, KeyboardInterrupt) as sync:
                raise DurabilityError(f"{target} was set aside but durability is uncertain: {sync}") from sync
    except BaseException as error:
        if isinstance(error, RecoveryRequired):
            raise RecoveryRequired(f"{error} Before images: {snapshots}") from error
        try:
            for name in reversed(removed):
                create(Path(name), remove_files[name])
            for name in reversed(written):
                before, after = changes[name]
                if written[name]:
                    write(name, before, expected=after, owner=written[name][0])
            if made:
                raise EditError("Published resources retained because ownership is uncertain.")
        except BaseException as rollback:
            paths = [*written, *made, *remove_files.values(), *snapshots]
            raise RecoveryRequired(
                f"{error} Rollback stopped: {rollback}. Check recovery paths: {', '.join(map(str, paths))}."
            ) from error
        if isinstance(error, DurabilityError):
            raise EditError(f"{error} The original state was restored and synced.") from error
        raise
    for snapshot in snapshots:
        directory = recovery_directory(snapshot.parent)
        try:
            os.unlink(snapshot.name, dir_fd=directory)
        finally:
            os.close(directory)
    return made


class History:
    """Undo and redo over whole files, shared by typing and structural edits.

    A step also owns the files it created, set aside when it is undone, and the resources it
    declared in a _quarto.yml, which are withdrawn without touching the rest of that file.
    """

    def __init__(self, limit=200, stash=None, owner=None):
        self.limit = limit
        self.owner = owner
        self.preserve = False
        self.done = []
        self.undone = []
        self.stash = stash          # where files of undone steps wait, made when first needed
        self.folder = None

    def aside(self):
        if self.folder is None:
            if self.stash:
                stash = Path(self.stash)
                missing = [directory for directory in (stash, *stash.parents) if not directory.exists()]
                stash.mkdir(parents=True, exist_ok=True, mode=0o700)
                for directory in missing:
                    sync_directory(directory.parent)
            folder = Path(tempfile.mkdtemp(prefix="undo-", dir=self.stash))
            sync_directory(folder.parent)
            self.folder = folder
        descriptor, name = tempfile.mkstemp(dir=self.folder)
        os.close(descriptor)
        return name

    def close(self):
        if self.folder and not self.preserve:
            shutil.rmtree(self.folder, ignore_errors=True)
            self.folder = None

    def verify_paths(self, paths):
        if self.owner is not None and any(
            not Path(path).resolve().is_relative_to(self.owner) for path in paths
        ):
            raise EditError("This transaction writes outside the open course.")

    def apply(self, changes, label, merge="", copies=None, declare=None):
        """changes maps a path to (before, after), copies a new file to its source, declare is
        (_quarto.yml, entries). Writes all of it or nothing."""
        changes = {path: pair for path, pair in changes.items() if pair[0] != pair[1]}
        configuration = None
        if declare:
            path, entries = declare
            before = read(path)
            configuration = {"path": path, "entries": entries, "before": before,
                             "after": declare_resources(before, entries)}
        if not changes and not copies and not configuration:
            return
        writes = dict(changes)
        if configuration:
            writes[configuration["path"]] = (configuration["before"], configuration["after"])
        self.verify_paths([*writes, *(copies or {})])
        made = commit(writes, copies, course=self.owner)
        files = [{"path": str(target), "digest": digest(target), "made": made[target], "aside": None}
                 for target in copies or {}]
        now = time.monotonic()
        last = self.done[-1] if self.done else None
        # One entry per burst of typing in the same place.
        if merge and last and last["merge"] == merge and now - last["time"] < 3 \
                and set(last["changes"]) == set(changes) \
                and all(last["changes"][path][1] == changes[path][0] for path in changes):
            last["changes"] = {path: (last["changes"][path][0], changes[path][1]) for path in changes}
            last["time"] = now
        else:
            self.done.append({"changes": changes, "label": label, "merge": merge, "time": now,
                              "files": files, "declared": configuration})
            del self.done[:-self.limit]
        self.undone.clear()

    def step(self, redo=False, used=None):
        """Undo or redo one step. `used(texts, files, configuration)` tells which of the files of
        the step would still be named once those texts are written: they are left in place."""
        source, target = (self.undone, self.done) if redo else (self.done, self.undone)
        if not source:
            raise EditError("Nothing to redo." if redo else "Nothing to undo.")
        entry = source[-1]
        changes = entry["changes"] if redo else \
            {path: (after, before) for path, (before, after) in entry["changes"].items()}
        self.verify_paths([*changes, *(item["path"] for item in entry["files"]),
                           *([entry["declared"]["path"]] if entry["declared"] else [])])
        writes, restore, remove, kept = dict(changes), {}, {}, []
        if redo:
            for item in entry["files"]:
                name = Path(item["path"]).name
                if os.path.exists(item["path"]):
                    if not os.path.isfile(item["path"]) or digest(item["path"]) != item["digest"]:
                        raise EditError(f"{name} holds something else now: not redone.")
                elif item["aside"]:
                    restore[item["path"]] = item["aside"]
                else:
                    raise EditError(f"{name} was removed since: not redone.")
        elif entry["files"]:
            # Reference scans cannot establish exclusive ownership of copied files.
            kept = [item["path"] for item in entry["files"]]
        configuration = entry["declared"]
        if configuration:
            pair = self.redeclared(configuration, redo, kept)
            if pair[0] != pair[1]:
                writes[configuration["path"]] = pair
        try:
            made = commit(writes, restore, remove, course=self.owner)
        except RecoveryRequired:
            self.preserve = True
            raise
        except (EditError, OSError) as error:
            for aside in remove.values():
                Path(aside).unlink(missing_ok=True)
            if str(error).startswith("The file changed on disk"):
                raise EditError("This step is older than a change made outside the application.")
            raise
        for item in entry["files"]:
            if item["path"] in remove:
                item["aside"] = remove[item["path"]]
                remove_empty(item["made"])
            elif item["path"] in restore:
                item["made"] = made[item["path"]]
                Path(item["aside"]).unlink(missing_ok=True)
                item["aside"] = None
        source.pop()
        entry["merge"] = ""
        target.append(entry)
        return dict(entry, kept=kept)

    @staticmethod
    def redeclared(configuration, redo, kept):
        """(now, wanted) text of a _quarto.yml: only the entries of the step come and go."""
        path, entries = configuration["path"], configuration["entries"]
        current = read(path)
        if redo:
            if current == configuration["before"]:
                return current, configuration["after"]
            present = set(yaml_list(current.splitlines(), "resources"))
            missing = [entry for entry in entries if entry not in present]
            return current, declare_resources(current, missing) if missing else current
        held = {Path(os.path.relpath(item, Path(path).parent)).as_posix() for item in kept}
        if current == configuration["after"] and not held & set(entries):
            return current, configuration["before"]
        return current, withdraw_resources(current, [entry for entry in entries if entry not in held])

    def rename(self, old, new):
        """A file that moved keeps its steps."""
        for entry in self.done + self.undone:
            if old in entry["changes"]:
                entry["changes"][new] = entry["changes"].pop(old)

    def forget(self, path):
        self.done = [entry for entry in self.done if path not in entry["changes"]]
        self.undone = [entry for entry in self.undone if path not in entry["changes"]]


# --- Resources -----------------------------------------------------------------------------------

def resource_tree(directory, limit=2000, folders=None):
    count = 0

    def visit(folder):
        nonlocal count
        if folders is not None:
            folders.append(folder)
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


def import_files(files, directory, root=None):
    """Stage imports in a pinned directory and publish with no replacement."""
    directory = Path(directory).absolute()
    root = Path(root).resolve() if root else directory.parent.resolve()
    try:
        parts = directory.relative_to(root).parts
    except ValueError as error:
        raise EditError("Import destination is outside the course.") from error
    if ".." in parts:
        raise EditError("Import destination is outside the course.")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    descriptor = os.open(root, flags)
    result = []
    try:
        for part in parts:
            try:
                os.mkdir(part, dir_fd=descriptor)
                os.fsync(descriptor)
            except FileExistsError:
                pass
            child = os.open(part, flags, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = child
        pinned = Path(f"/proc/self/fd/{descriptor}")
        for name in files:
            source = Path(name)
            if not source.is_file():
                raise EditError(f"{source.name} is not a file.")
            target = free_path(pinned / source.name, source)
            if target.is_symlink():
                raise EditError(f"{target.name} is a symbolic link.")
            if target.exists():
                if not target.is_file() or digest(target) != digest(source):
                    raise EditError(f"{target.name} appeared meanwhile; nothing was changed.")
            else:
                temporary = f".qwb-import-{uuid.uuid4().hex}.tmp"
                with source.open("rb") as reader, (pinned / temporary).open("xb") as writer:
                    try:
                        shutil.copyfileobj(reader, writer)
                        writer.flush()
                        os.fsync(writer.fileno())
                        os.link(temporary, target.name, src_dir_fd=descriptor, dst_dir_fd=descriptor)
                        os.fsync(descriptor)
                    finally:
                        (pinned / temporary).unlink()
            result.append(str(directory / target.name))
        return result
    finally:
        os.close(descriptor)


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


def withdraw_resources(text, entries):
    """Remove those entries from the resources list, and the list when nothing is left in it."""
    wanted = {f"- {entry}" for entry in entries}
    lines = [line for line in text.splitlines(keepends=True) if line.strip() not in wanted]
    for index, line in enumerate(lines):
        if re.match(r"^resources\s*:\s*$", line) \
                and not (index + 1 < len(lines) and lines[index + 1].lstrip().startswith("-")):
            del lines[index]
            break
    return "".join(lines)
