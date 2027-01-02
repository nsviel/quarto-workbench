"""Quarto Workbench backend: JSON lines on stdin and stdout, one instance per window.

The .qmd files stay the only source of truth. Every write goes through History, which refuses to
overwrite a file that changed since it was read.
"""

import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import stat
import subprocess
import sys
import threading
import time
import traceback

sys.dont_write_bytecode = True
sys.path.append(str(Path(__file__).resolve().parents[2] / "platform"))

import app_paths  # noqa: E402
import contexts
import project
import qmd
import render
import resources
import selection
import syntax
import watch

CACHE = app_paths.cache_dir()
STATE = app_paths.state_dir() / "quickshell/workbench"

PREVIEWS_KEPT = 8
TRACE_THUMBS = os.environ.get("QWB_THUMB_TRACE") == "1"
output_lock = threading.Lock()


# A wider folder, such as the home directory, is a mistake rather than a course.
DOCUMENT_LIMIT = 200
EMPTY_EXTENSION = contexts.fingerprint({})


def emit(kind, **values):
    with output_lock:
        sys.stdout.write(json.dumps({"type": kind, **values}, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def source_hashes(document):
    """Stable key of every slide: its content, then its rank among identical contents."""
    seen, result = {}, {}
    for node in document.slides():
        source = document.source(node.start, node.end).strip()
        digest = hashlib.sha256(source.encode()).hexdigest()[:16]
        seen[digest] = seen.get(digest, 0) + 1
        result[node.id] = f"{digest}.{seen[digest]}"
    return result


def parse(path, text):
    return qmd.parse(text, default_level=project.slide_level(Path(path)))


def tree_of(document):
    hashes = source_hashes(document)

    def annotate(node):
        if node["kind"] == "slide":
            node["hash"] = hashes[node["id"]]
        node["children"] = [annotate(child) for child in node["children"]]
        return node

    return annotate(qmd.tree(document))


class Renderer(threading.Thread):
    """Owns q2 and the browser, so the interface never waits for them.

    Only the latest render and the latest preview asked for are worth running. Thumbnails are captured
    one at a time, for the slides the window last said it shows.

    Code cells run only for a render asked with execution, once, on the text it was asked for. Every
    other render leaves them as code.
    """

    def __init__(self):
        super().__init__(daemon=True)
        self.wake = threading.Condition()
        self.next_render = None     # (path,)
        self.next_execution = None  # (path, source): asked with execution, not yet started
        self.next_preview = None    # (path, name, step, fragment)
        self.wanted = []            # (path, hashes, source), the presentation shown first
        self.work = False           # there may be a wanted thumbnail to capture
        self.project_generation = 0
        self.active_generation = 0
        self.generation = 0         # raised to have the decks in view rendered again
        self.extension_revisions = {}  # document -> observed extension generation
        self.failed = {}            # document -> source that did not render
        self.broken = set()         # thumbnails that could not be captured
        self.captured = 0           # since the cache was last pruned
        self.current = None         # the document last asked to be rendered
        self.browser = None
        self.deck = None
        self.decks = {}             # document -> {page, hashes: {hash: (h, v)}, indexes}
        self.stopping = False
        self.revision = 0
        # Present: what was last asked to be rendered, and the deck waiting for it.
        self.lock = threading.Lock()
        self.latest = {}            # document -> source of the last request
        self.rendering = None
        self.presenting = None      # document to open once its render is there
        self.show = None            # opens a rendered page; set by the workbench

    def submit(self, kind, *job):
        with self.wake:
            if kind == "execution":
                # It gives what a render of this document still waiting would, and more.
                if self.next_render and self.next_render[0] == job[0]:
                    self.next_render = None
                self.next_execution = job
            elif kind == "render":
                self.next_render = job
            elif kind == "preview":
                self.next_preview = job
            else:
                self.stopping = True
            self.wake.notify()

    def take(self, kind):
        with self.wake:
            job = getattr(self, "next_" + kind)
            setattr(self, "next_" + kind, None)
            return job

    def want(self, wanted, refresh=False):
        """Replace what is wanted: whatever was asked before and is not there is given up."""
        with self.wake:
            if refresh:
                self.generation += 1
                self.failed.clear()
                self.broken.clear()
            self.wanted, self.work = wanted, True
            self.wake.notify()

    def invalidate_extensions(self, documents):
        with self.wake:
            with self.lock:
                for doc in documents:
                    self.extension_revisions[doc] = self.extension_revisions.get(doc, 0) + 1
                    self.failed.pop(doc, None)
                    index_path(doc).unlink(missing_ok=True)
                    emit("extensionInvalidated", doc=doc)
            self.work = True
            self.wake.notify()

    def reset(self):
        with self.wake:
            self.wanted, self.current = [], None
            self.project_generation += 1
            self.extension_revisions = {}
            self.next_render = self.next_execution = self.next_preview = None
            self.work = False
            with self.lock:
                self.latest.clear()
                self.presenting = None
            self.wake.notify()

    def publish(self, event, **fields):
        emit(event, generation=self.active_generation, **fields)

    def request(self, path, source, execute=False):
        self.current = str(path)
        with self.lock:
            self.latest[str(path)] = source
            # Only the latest render request is run: a deck waited for elsewhere will not come.
            dropped = self.presenting not in (None, str(path)) and self.presenting
            if dropped:
                self.presenting = None
        if dropped:
            emit("present", doc=dropped, state="failed",
                 message="Not presented: another document was opened.")
        if execute:
            self.submit("execution", path, source)
        else:
            self.submit("render", path)

    def present(self, path, source):
        """Open the deck of `path` at its start, as soon as it shows `source`."""
        name = str(path)
        with self.lock:
            entry = self.decks.get(name)
            asked = self.next_execution is not None and str(self.next_execution[0]) == name
            latest = self.latest.get(name) == source
            if entry and entry.get("extension", 0) == self.extension_revisions.get(name, 0) and entry["key"] == source and self.rendering != name and latest and not asked:
                return self.open_presentation(name, entry["page"])
            self.presenting = name
            waiting = latest and (self.rendering == name or self.next_render is not None or asked)
        emit("present", doc=name, state="waiting")
        if not waiting:
            self.request(path, source)

    def open_presentation(self, name, page):
        self.presenting = None
        try:
            self.show(page)
        except qmd.EditError as error:
            emit("present", doc=name, state="failed", message=str(error))
        else:
            emit("present", doc=name, state="open")

    def presentation_failed(self, name):
        with self.lock:
            if self.active_generation != self.project_generation or self.presenting != name:
                return
            self.presenting = None
        emit("present", doc=name, state="failed",
             message="Not presented: the presentation does not render.")

    def run(self):
        while True:
            with self.wake:
                while not (self.stopping or self.next_render or self.next_execution or self.next_preview
                           or self.work or self.active_generation != self.project_generation):
                    self.wake.wait()
                if self.stopping:
                    break
                switched = self.active_generation != self.project_generation
                if switched:
                    self.active_generation = self.project_generation
                    self.decks.clear()
                    self.failed.clear()
                    self.broken.clear()
                    self.deck = None
                preview = self.take("preview")
                job = preview or self.take("execution") or self.take("render")
                wanted = self.wanted
                self.work = False
            if switched and self.browser:
                try:
                    self.browser.call("Page.navigate", url="about:blank")
                except render.RenderError:
                    self.restart_browser()
            if job:
                self.attempt(self.preview if preview else self.render, *job)
                self.work = True
            else:
                self.serve(wanted)
        self.restart_browser()

    def attempt(self, action, path, *arguments):
        try:
            action(path, *arguments)
            return True
        except Exception as error:      # The worker must survive an unexpected page.
            self.restart_browser()
            message = str(error) if isinstance(error, render.RenderError) \
                else f"{type(error).__name__}: {error}"
            self.publish("render", doc=str(path), state="error", log=message)
            self.presentation_failed(str(path))
            return False
        finally:
            self.rendering = None

    def serve(self, wanted):
        """One step towards the wanted thumbnails: render a deck, or capture one slide."""
        for path, names, source in wanted:
            entry = self.decks.get(path)
            current = path == self.current
            # The document shown is rendered when the window asks: here only to refresh it. Another
            # one is rendered when its slides come into view. Never with execution.
            stale = entry is None or entry["generation"] != self.generation \
                or entry.get("extension", 0) != self.extension_revisions.get(path, 0) \
                or not current and entry["key"] != source
            if stale and not (current and entry is None) and self.failed.get(path) != source:
                if not self.attempt(self.render, Path(path)):
                    self.failed[path] = source
                self.work = True
                return
            if entry is None:
                continue
            for name in names:
                missing = [(index, target) for index, target in
                           zip(entry["indexes"].get(name, ()), entry["planned"].get(name, ()))
                           if target not in self.broken and not os.path.isfile(target)]
                if not missing:
                    continue
                self.work = True
                if self.attempt(self.capture, Path(path), entry, missing):
                    with self.lock:
                        if entry.get("extension", 0) == self.extension_revisions.get(path, 0):
                            self.publish("thumbs", doc=path, thumbs={name: entry["planned"][name]})
                else:
                    self.broken.update(target for _, target in missing)
                return
        if self.captured:
            self.captured = 0
            prune(CACHE / "thumbs")

    def capture(self, path, entry, missing):
        if self.deck is None or str(self.deck.page) != entry["page"]:
            self.load(Path(entry["page"]))
        for index, target in missing:
            start = time.monotonic() if TRACE_THUMBS else None
            self.deck.capture(index, Path(target))
            if start is not None:
                self.publish("thumbTrace", phase="capture", at=time.time_ns() // 1_000_000,
                     ms=round((time.monotonic() - start) * 1000, 1))
            self.captured += 1

    def restart_browser(self):
        self.deck = None
        if self.browser:
            self.browser.close()
            self.browser = None

    def load(self, page):
        if self.browser is None or not self.browser.alive():
            self.browser = render.Browser(CACHE / "chromium", CACHE / "chromium.log")
        self.deck = render.Deck(self.browser, page)
        return self.deck

    def render(self, path, source=None):
        """Render `path`, executing its code only when given the `source` it was asked for."""
        with self.lock:
            self.rendering = str(path)
        revision = self.extension_revisions.get(str(path), 0)
        extension_digest = EMPTY_EXTENSION

        def mirrored(digest):
            nonlocal extension_digest
            extension_digest = digest

        self.publish("render", doc=str(path), state="running")
        page, log, executed, text = render.q2_render(path, CACHE / "render", source, on_extensions=mirrored)
        document = parse(path, text)
        executable = render.executable_cells(text)
        if source is not None and not executed:
            self.publish("notice", message=f"{path.name} changed since execution was asked: nothing was run.")
        warnings = [line for line in log.splitlines() if re.match(r"\s*(Warning|Error)\b", line)]
        deck = self.load(page)
        mapping, exact = render.align(document, deck.slides)
        hashes = source_hashes(document)
        hashes["title"] = "title"
        keys = deck.keys("" if extension_digest == EMPTY_EXTENSION else extension_digest)
        thumbs = CACHE / "thumbs"
        thumbs.mkdir(parents=True, exist_ok=True, mode=0o700)
        suffix = render.image_format()[1]
        planned = {hashes[node]: [str(thumbs / f"{keys[index]}.{suffix}") for index in indexes]
                   for node, indexes in mapping.items()}
        entry = {"page": str(page), "indexes": {hashes[node]: indexes for node, indexes in mapping.items()},
                 "positions": [(slide["h"], slide["v"], slide["fragments"]) for slide in deck.slides]}
        entry.update(key=text, generation=self.generation, planned=planned)
        entry["extension"] = revision
        available = {name: files for name, files in planned.items() if all(map(os.path.isfile, files))}
        with self.lock:
            if (revision != self.extension_revisions.get(str(path), 0)
                    or self.active_generation != self.project_generation):
                return
            self.decks[str(path)] = entry
            self.failed.pop(str(path), None)
            self.publish("render", doc=str(path), state="ok", log=log, warnings=len(warnings), exact=exact,
                slides=len(deck.slides), rev=document.revision,
                fragmentCounts=[slide["fragments"] for slide in deck.slides],
                numbers={node: [index + 1 for index in indexes] for node, indexes in mapping.items()},
                skippedCode=executable and not executed)
            self.rendering = None
            if (self.presenting == str(path)
                    and self.latest.get(str(path), entry["key"]) == entry["key"]):
                self.open_presentation(str(path), entry["page"])
            save_index(path, planned, extension_digest)
            self.publish("thumbs", doc=str(path), thumbs=available)

    def preview(self, path, name, step, fragment):
        entry = self.decks.get(str(path))
        if (not entry or entry.get("extension", 0) != self.extension_revisions.get(str(path), 0)
                or name not in entry["indexes"]):
            return
        if self.deck is None or str(self.deck.page) != entry["page"]:
            self.load(Path(entry["page"]))
        indexes = entry["indexes"][name]
        index = indexes[min(max(step, 0), len(indexes) - 1)]
        directory = CACHE / "preview"
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        count = entry["positions"][index][2]
        shown = count if fragment < 0 else min(fragment, count)
        # The window loads each image after hearing of it: the latest ones stay until it has.
        for old in sorted(directory.glob("*"), key=lambda item: item.stat().st_mtime_ns)[:1 - PREVIEWS_KEPT]:
            old.unlink(missing_ok=True)
        self.revision += 1
        target = directory / f"{os.getpid()}-{self.revision}.{render.image_format()[1]}"
        self.deck.capture(index, target, shown - 1)
        if TRACE_THUMBS:
            self.publish("thumbTrace", phase="preview-ready", at=time.time_ns() // 1_000_000)
        self.publish("preview", doc=str(path), hash=name, step=step, fragment=shown, fragments=count,
             path=str(target))


def index_path(path):
    return CACHE / "index" / (hashlib.sha256(str(path).encode()).hexdigest()[:20] + ".json")


def save_index(path, planned, extension):
    target = index_path(path)
    target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    target.write_text(json.dumps({"extension": extension, "thumbs": planned}))


def load_index(path, extension=EMPTY_EXTENSION):
    try:
        cached = json.loads(index_path(path).read_text())
        if cached.get("extension", EMPTY_EXTENSION) != extension:
            return {}
        planned = cached.get("thumbs", cached)
        return {name: files for name, files in planned.items() if all(map(os.path.isfile, files))}
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        return {}


def prune(directory, keep=4000, size=256 << 20):
    """Remove the thumbnails unused for the longest beyond so many files, or so many bytes."""
    files = sorted(((item.stat(), item) for item in directory.glob("*.*")),
                   key=lambda found: found[0].st_mtime, reverse=True)
    total = 0
    for count, (status, item) in enumerate(files):
        total += status.st_size
        if count >= keep or total > size:
            item.unlink(missing_ok=True)


class Workbench:
    def __init__(self):
        self.history = project.History(stash=CACHE / "undo")
        self.renderer = Renderer()
        self.renderer.show = self.show_presentation
        self.presentation = None    # the Chromium process of Present
        self.highlighter = syntax.Highlighter(emit)
        self.course = None
        self.course_generation = 0
        self.files = {}             # path -> [stat signature, text]
        self.seen = {}              # path -> revision the editor's lines were last taken from
        self.current = None
        self.watcher = watch.Watcher(project.EXCLUDED)
        self.extension_watcher = watch.Watcher(project.RENDER_EXCLUDED, all_files=True,
                                               relevant=self.extension_event)
        self.extension_parents = {}
        self.extension_folders = set()
        self.extension_states = {}
        self.default_contexts = None
        self.extension_contexts = {}
        self.resource_watcher = watch.Watcher(project.EXCLUDED, all_files=True)
        self.listed = []            # what the window was told the presentations are
        self.detached = None        # the open document, listed though no longer a presentation
        self.clipboard = None       # {doc, cut, items} taken from a presentation by the structure

    # --- Documents -------------------------------------------------------------------------------

    def signature(self, path):
        try:
            status = os.stat(path)
            return status.st_mtime_ns, status.st_size, status.st_ino
        except OSError:
            return None

    def document(self, path):
        path = str(path)
        if path not in self.files:
            raise qmd.EditError("This document is not part of the open course.")
        return parse(path, self.files[path][1])

    def refresh(self, path):
        path = str(path)
        signature = self.signature(path)
        self.files[path] = [signature, project.read(path)]
        document = self.document(path)
        emit("tree", doc=path, rev=document.revision, tree=tree_of(document),
             title=project.front_title(document.lines[:document.body]),
             pagetitle=project.front_title(document.lines[:document.body], ("pagetitle",)),
             lineCount=len(document.lines), hasTitle=bool(
                 qmd.front_matter_value(document.lines, document.body, "title")))

    # --- Presentations ---------------------------------------------------------------------------

    def observe(self):
        folders = []
        project.documents(self.course, DOCUMENT_LIMIT, folders)
        if not self.watcher.watch(folders, project.above(self.course)):
            emit("notice", message="Some folders cannot be watched: open the folder again to see "
                                   "what changes in them.")

    def listing(self, documents):
        labels = [project.label(self.course, path) for path in documents]
        relative = [path.relative_to(self.course).as_posix() for path in documents]
        resolved = {}
        listing = []
        for path, label, name in zip(documents, labels, relative):
            root = project.project_root(path)
            if root not in resolved:
                resolved[root] = contexts.describe(root)
            listing.append({"path": str(path), "relative": name,
                            "label": label if labels.count(label) == 1 else name,
                            "contexts": resolved[root]})
        return listing

    def course_contexts(self):
        if self.course:
            root = project.project_root(self.course / "index.qmd")
            if (root / "_quarto.yml").is_file():
                return contexts.describe(root)
        return None

    def extension_event(self, folder, name):
        return ((folder in self.extension_folders and not contexts.ignored(name))
                or name in self.extension_parents.get(folder, ()))

    def observe_extensions(self, *, initial=False):
        roots = {project.project_root(Path(item["path"])) for item in self.listed}
        default = self.course_contexts()
        if default:
            roots.add(Path(default["project"]["logical"]))
        if initial or default != self.default_contexts:
            self.default_contexts = default
            if not initial:
                emit("courseContexts", contexts=default)
        parents = {str(root): {"_extensions"} for root in roots}
        directories = set()
        physical_states, current = {}, {}
        for root in sorted(roots):
            try:
                target = (root / "_extensions").resolve()
                # A broken link can become usable when its target appears.
                if target.parent.is_dir():
                    parents.setdefault(str(target.parent), set()).add(target.name)
            except (OSError, RuntimeError):
                pass
            physical = contexts.extensions(root)
            if physical is None:
                current[root] = None
                continue
            identity = f"extensions:{physical}"
            self.extension_contexts[identity] = physical
            if physical not in physical_states:
                try:
                    folders, files = render.extension_inventory(physical)
                except render.RenderError as error:
                    emit("notice", message=str(error))
                    folders, files = {Path(".")}, {}
                for folder in folders:
                    try:
                        resolved = (physical / folder).resolve(strict=True)
                        if resolved.is_relative_to(physical):
                            directories.add(str(resolved))
                    except (OSError, RuntimeError):
                        pass
                physical_states[physical] = contexts.fingerprint(files)
            current[root] = (physical, physical_states[physical])
        self.extension_parents, self.extension_folders = parents, directories
        if not self.extension_watcher.watch(sorted(parents.keys() | directories)):
            emit("notice", message="Some extension folders cannot be watched.")
        previous, self.extension_states = self.extension_states, current
        if initial:
            return
        changed = {root for root, state in current.items() if root in previous and previous[root] != state}
        documents = [item["path"] for item in self.listed if project.project_root(Path(item["path"])) in changed]
        if documents:
            self.renderer.invalidate_extensions(documents)
            if self.current in documents:
                self.request_render(self.current)

    def load(self, path):
        try:
            self.refresh(path)
            extension = self.extension_states.get(project.project_root(Path(path)))
            cached = load_index(path, extension[1] if extension else EMPTY_EXTENSION)
            if cached:
                emit("thumbs", doc=str(path), thumbs=cached)
        except (OSError, UnicodeError) as error:
            emit("error", message=f"{Path(path).name}: {error}")

    def renamed(self, previous, documents, moves):
        """old -> new path of the presentations that moved."""
        found, gone = {}, [old for old in previous if not os.path.exists(old)]
        for old in gone:
            new = watch.moved(old, moves)
            if new != old and os.path.isfile(new):
                found[old] = new
        # Not every move is seen, into a folder made an instant before for one: a new file holding
        # exactly what a vanished one held is that one, when no other could be.
        new = {str(path) for path in documents} - set(previous) - set(found.values())
        for old in gone:
            if old in found or old not in self.files:
                continue
            same = []
            for path in new:
                try:
                    if project.read(path) == self.files[old][1]:
                        same.append(path)
                except (OSError, UnicodeError):
                    pass
            if len(same) == 1 and [self.files[other][1] for other in gone if other in self.files].count(
                    self.files[old][1]) == 1:
                found[old] = same[0]
        return found

    def rescan(self, moves):
        """List the presentations again after a change in the project, and say what became of them."""
        if not self.course:
            return
        self.observe()      # first, so that what appears in a new folder is not missed
        documents = project.documents(self.course, DOCUMENT_LIMIT)
        if len(documents) > DOCUMENT_LIMIT:
            emit("error", message="Too many .qmd files in this folder: its list is no longer updated.")
            return
        shown = [str(path) for path in project.presentations(documents)]
        previous = [item["path"] for item in self.listed]
        renamed = self.renamed(previous, documents, moves)
        # The open document stays while its file is there: typing in it may be what makes it, for a
        # moment or for good, something else than a presentation.
        current = renamed.get(self.current, self.current)
        detached = None
        if self.current in previous and current not in shown and current in map(str, documents):
            shown.append(current)
            detached = current
        listing = self.listing([path for path in documents if str(path) in shown])
        if detached and detached != self.detached:
            emit("notice", message=f"{Path(detached).name} no longer renders as a presentation; "
                                   "it stays listed while it is open.")
        self.detached = detached
        title = project.course_title(self.course, [Path(item["path"]) for item in listing])
        if listing == self.listed and not renamed and title == self.title:
            if self.course_contexts() != self.default_contexts:
                self.observe_extensions()
            return
        self.title = title
        self.listed = listing
        for old, new in renamed.items():
            self.history.rename(old, new)
            if self.clipboard and self.clipboard["doc"] == old:
                self.clipboard["doc"] = new
                self.publish_clipboard()
            if old in self.files:
                self.files[new] = self.files.pop(old)
            if old in self.seen:
                self.seen[new] = self.seen.pop(old)
        self.current = current
        shown = [item["path"] for item in listing]
        removed = [path for path in previous if path not in shown and path not in renamed]
        for path in removed:
            # That of the open document is kept: its unsaved typing may have to be written back.
            if path != self.current:
                self.files.pop(path, None)
        emit("presentations", documents=listing, title=title, renamed=renamed, removed=removed)
        self.observe_extensions()
        for path in shown:
            if path not in previous:
                self.load(path)
        if current in renamed.values():
            self.request_render(current)

    def watch(self):
        for path, (signature, text) in list(self.files.items()):
            current = self.signature(path)
            if current == signature:
                continue
            if current is None:
                # Kept: an editor may be replacing it, and it is read again when it is back.
                self.files[path][0] = None
                continue
            try:
                updated = project.read(path)
                if updated == text:
                    self.files[path][0] = current
                    continue
                # Older undo steps would write over what was just done elsewhere.
                self.history.forget(path)
                self.refresh(path)
            except (OSError, UnicodeError):
                continue                    # Half written: the next look reads it.
            emit("external", doc=path)
            if path == self.current:
                self.request_render(path)

    # --- Commands --------------------------------------------------------------------------------

    def command_open(self, course):
        directory = Path(course).resolve()
        if not directory.is_dir():
            raise qmd.EditError("This folder no longer exists.")
        folders = []
        documents = project.documents(directory, DOCUMENT_LIMIT, folders)
        if len(documents) > DOCUMENT_LIMIT:
            raise qmd.EditError("Too many .qmd files in this folder. Choose a course folder.")
        self.history.close()
        self.history = project.History(stash=CACHE / "undo", owner=directory)
        self.course_generation += 1
        self.course, self.files = directory, {}
        self.seen.clear()
        self.renderer.reset()
        self.current = self.detached = self.clipboard = None
        self.watcher.take()
        self.resource_watcher.take()
        self.resource_watcher.watch([])
        self.observe()
        documents = project.presentations(project.documents(directory, DOCUMENT_LIMIT))
        self.listed = self.listing(documents)
        self.observe_extensions(initial=True)
        self.title = project.course_title(directory, documents)
        emit("course", generation=self.course_generation, path=str(directory), name=directory.name,
             title=self.title, documents=self.listed, contexts=self.default_contexts)
        for path in documents:
            self.load(path)
        # Transactions leave before images or a staged/displaced revision on disk.
        # Their presence warrants inspection and does not establish commit status.
        for folder in map(Path, folders):
            snapshots = folder / ".qwb-recovery"
            paths = sorted(folder.glob(".qwb-write-*.tmp"))
            try:
                if not snapshots.is_symlink() and snapshots.is_dir() and any(snapshots.iterdir()):
                    paths.insert(0, snapshots)
            except OSError:
                paths.insert(0, snapshots)
            for path in paths:
                emit("recovery", path=str(path))

        fallback = project.recovery_fallback(directory)
        try:
            descriptor = project.recovery_directory(fallback)
        except OSError:
            pass
        else:
            try:
                if os.listdir(descriptor):
                    emit("recovery", path=str(fallback))
            finally:
                os.close(descriptor)

    def command_render(self, doc, execute=False, rev=""):
        """`execute` runs the code cells this once, of the revision `rev` the window showed."""
        if execute:
            self.watch()
            if rev != self.document(doc).revision:
                raise qmd.EditError("The document changed; nothing was run.")
        else:
            self.document(doc)
        if self.detached not in (None, doc):
            self.watcher.mark()     # left: it goes from the list
        self.current = doc
        self.request_render(doc, execute)

    def request_render(self, doc, execute=False):
        self.renderer.request(Path(doc), self.files[doc][1], bool(execute))

    def command_previews(self, wanted, refresh=False):
        requests = []
        for item in wanted:
            if item["doc"] in self.files:
                requests.append((item["doc"], list(item["hashes"]), self.files[item["doc"]][1]))
        # Kept longest in the cache: what was shown last.
        hits = 0
        for doc, names, _ in requests:
            planned = self.renderer.decks.get(doc, {}).get("planned", {})
            for target in (target for name in names for target in planned.get(name, ())):
                try:
                    os.utime(target)
                    if TRACE_THUMBS:
                        hits += 1
                except OSError:
                    pass
        if TRACE_THUMBS:
            emit("thumbTrace", phase="wanted", at=time.time_ns() // 1_000_000,
                 slides=sum(len(names) for _, names, _ in requests), files=hits)
        self.renderer.want(requests, bool(refresh))

    def command_preview(self, doc, hash, step=0, fragment=-1):
        self.renderer.submit("preview", Path(doc), hash, int(step), int(fragment))

    def command_extension_source(self, identity, token, instruction=""):
        """Prepare a bounded view of the discovered extensions directory for this turn."""
        try:
            directory = self.extension_contexts[identity]
            _, files = render.inventory(directory, extension=True)
            names, sources = [], []
            inventory_budget, source_budget = 16000, 54000
            truncated = False
            for relative in sorted(files):
                name = str(relative)
                try:
                    candidate = contexts.source_path(directory, name)
                    if candidate.resolve() != candidate:
                        continue
                except (OSError, ValueError):
                    continue
                size = len(json.dumps(name)) + 2
                if size > inventory_budget or len(names) >= 500:
                    truncated = True
                    continue
                inventory_budget -= size
                names.append(name)
            # A path or filename mentioned in the prompt gets first use of the source budget.
            query = instruction.casefold()
            ordered = sorted(names, key=lambda name: not (
                name.casefold() in query or Path(name).name.casefold() in query))
            for name in ordered:
                if source_budget <= 0:
                    break
                try:
                    snapshot = contexts.source_snapshot(directory, name)
                except (OSError, UnicodeError, ValueError):
                    continue
                size = len(json.dumps({"name": name, "source": snapshot["source"]})) + 2
                if size <= source_budget:
                    source_budget -= size
                    sources.append(dict(snapshot, name=name))
            emit("extensionSource", token=token, identity=identity, files=names, sources=sources,
                 truncated=truncated or len(sources) < len(names))
        except (KeyError, OSError, UnicodeError, ValueError, render.RenderError) as error:
            emit("extensionSource", token=token, identity=identity, error=str(error))

    def command_extension_apply_plan(self, identity, plan):
        try:
            directory = self.extension_contexts[identity]
            recovery = STATE / "extension-recovery" / hashlib.sha256(os.fsencode(directory)).hexdigest()
            contexts.apply_extension_plan(directory, plan, recovery)
        except (KeyError, OSError, UnicodeError, ValueError, TypeError, qmd.EditError) as error:
            emit("extensionApplied", error=str(error))
        else:
            emit("extensionApplied")

    def command_extension_apply(self, identity, name, base, text, fileIdentity, gitRoot):
        try:
            directory = self.extension_contexts[identity]
            recovery = STATE / "extension-recovery" / hashlib.sha256(os.fsencode(directory)).hexdigest()
            contexts.source_snapshot(directory, name, (base, text, fileIdentity, gitRoot), recovery=recovery)
        except (KeyError, OSError, UnicodeError, ValueError, qmd.EditError) as error:
            emit("extensionApplied", error=str(error))
        else:
            emit("extensionApplied", name=name)

    def command_source(self, doc, start, end, token=0):
        try:
            document = self.document(doc)
        except qmd.EditError:
            if isinstance(token, str) and token.startswith("assistant-source:"):
                emit("assistantSourceFailed", token=token)
                return
            raise
        start = max(0, min(int(start), len(document.lines)))
        end = max(start, min(int(end), len(document.lines)))
        text = document.source(start, end).replace("\r\n", "\n")
        self.seen[doc] = document.revision
        gaps = [{**gap, "line": gap["line"] - start} for gap in qmd.gaps(document, start, end)]
        emit("source", doc=doc, start=start, end=end, text=text, rev=document.revision, token=token,
             gaps=gaps)

    def command_syntax(self, doc, start, base, text, token=0, written=None):
        if doc in self.files:
            self.highlighter.submit(doc=doc, source=self.files[doc][1], start=int(start), base=base,
                                    text=text, token=token, written=written)

    def command_expand(self, doc, start, base, text, first, last, tokens=(), token=0, written=None):
        """The next wider selection around [first, last], in the document as it is being typed."""
        composed, shown, _ = syntax.compose(self.document(doc).text, int(start), base, text, written)
        found = selection.expand(parse(doc, composed), shown, tokens, first, last)
        emit("expanded", doc=doc, token=token, range=found)

    def command_structures(self, doc, start, base, text, token=0, written=None):
        """The structures of the lines shown, for the margin of the editor."""
        composed, shown, count = syntax.compose(self.document(doc).text, int(start), base, text, written)
        emit("structures", doc=doc, token=token,
             structures=selection.structures(parse(doc, composed), shown, count))

    def command_edit(self, doc, start, base, text, token=0, **options):
        try:
            self.save(doc, start, base, text, token, **options)
        except Exception as error:
            # Whatever went wrong, the editor is told: it keeps its text and may try again.
            if not isinstance(error, (OSError, UnicodeError, qmd.EditError)):
                traceback.print_exc()
            try:
                copy = str(project.recover(STATE / "recovery", Path(doc), text))
            except OSError:
                copy = ""
            emit("unsaved", doc=doc, token=token, message=str(error), recovery=copy)

    def save(self, doc, start, base, text, token, before=None, whole=False, sent=None, rev=None, generation=None):
        """Replace the lines that held `base` by `text`.

        `before` is the buffer a snippet replaced: what was typed up to there is one undo step, the
        expansion another. A change that is `whole`, such as a proposal applied, is a step of its own.
        `sent` is what a backend that stopped was asked to write: the file may hold it already.
        """
        if generation is not None and generation != self.course_generation:
            raise qmd.EditError("The project changed; this save request expired.")
        self.watch()
        base_revision = self.document(doc).revision
        if rev and rev != base_revision:
            copy = project.recover(STATE / "recovery", Path(doc), text)
            emit("conflict", doc=doc, token=token, recovery=str(copy), text=text)
            return
        if sent is not None:
            written = [line.rstrip("\r\n") for line in qmd.split_lines(sent)]
            held = [line.rstrip("\r\n") for line in self.document(doc).lines]
            if written and held[int(start):int(start) + len(written)] == written:
                base = sent
        if before is not None and before.rstrip("\n") != base.rstrip("\n"):
            start = self.write(doc, start, base, before, token, keep=text)
            if start is None:
                return
            base = before
        start = self.write(doc, start, base, text, token, snippet=before is not None or whole)
        if start is None:
            return
        emit("saved", doc=doc, token=token, start=start, end=start + len(qmd.split_lines(text)),
             baseRev=base_revision, rev=self.document(doc).revision,
             text=text if not text or text.endswith("\n") else text + "\n")
        self.changed(doc)

    def write(self, doc, start, base, text, token, snippet=False, keep=None):
        """Save `text` over `base`; return its first line, or None on a conflict."""
        document = self.document(doc)
        if text and not text.endswith("\n"):
            text += "\n"
        found = self.replaced(document, start, base, text)
        # No line to find the place by: only the file the lines were taken from can receive them.
        if (doc in self.seen and self.seen[doc] != document.revision) or (
            not base and self.seen.get(doc) != document.revision
        ):
            found = None
        if found is None:
            text = text if keep is None else keep
            copy = project.recover(STATE / "recovery", Path(doc), text)
            emit("conflict", doc=doc, token=token, recovery=str(copy), text=text)
            return None
        start, updated = found
        self.history.apply({doc: (document.text, updated)}, "snippet" if snippet else "typing",
                           merge="" if snippet else f"{doc}:{start}")
        self.refresh(doc)
        self.seen[doc] = self.document(doc).revision
        return start

    def replaced(self, document, start, base, text):
        """(first line, new text of the file) with `text` over `base`, None where `base` is not."""
        newline = qmd.newline_of(document.text)
        if base and not base.endswith("\n"):
            base += "\n"
        if text and not text.endswith("\n"):
            text += "\n"
        new = text.replace("\n", newline)
        # Compared line by line: a file may mix line endings.
        wanted = [line.rstrip("\r\n") for line in qmd.split_lines(base)]
        lines = [line.rstrip("\r\n") for line in document.lines]
        count = len(wanted)
        start = int(start)
        if lines[start:start + count] != wanted:
            return None
        updated = document.source(0, start) + new + document.source(start + count, len(document.lines))
        if not document.text.endswith(("\n", "\r")) and start + count >= len(document.lines):
            updated = updated.removesuffix(newline)
        return start, updated

    # --- A document whose file is gone -----------------------------------------------------------

    def whole(self, doc, start, base, text):
        """The last text known of the file with the typing in it, or the typing alone."""
        found = self.replaced(self.document(doc), start, base, text)
        return found[1] if found else text

    def command_orphan(self, doc, start, base, text, token=0):
        copy = project.recover(STATE / "recovery", Path(doc), self.whole(doc, start, base, text))
        emit("orphaned", doc=doc, token=token, recovery=str(copy), text=text)

    def command_restore(self, doc, start, base, text, token=0):
        path = Path(doc)
        self.history.verify_paths([path])
        if path.exists():
            raise qmd.EditError("The file is there again; nothing was written.")
        path.parent.mkdir(parents=True, exist_ok=True)
        project.write(path, self.whole(doc, start, base, text))
        self.refresh(doc)
        self.seen[doc] = self.document(doc).revision
        emit("restored", doc=doc, token=token, rev=self.document(doc).revision, text=text if not text or text.endswith("\n") else text + "\n")
        self.watcher.mark()
        self.changed(doc)

    def changed(self, *docs):
        if self.current in docs:
            self.request_render(self.current)
        emit("history", undo=bool(self.history.done), redo=bool(self.history.undone))

    # --- Clipboard of the structure ----------------------------------------------------------------

    def command_clip(self, doc, ids, cut=False, rev=""):
        """Take note of the selection. A cut changes nothing until it is pasted."""
        self.watch()
        document = self.document(doc)
        if rev and rev != document.revision:
            raise qmd.EditError("The document changed; select the slides again.")
        self.clipboard = {"doc": doc, "cut": bool(cut), "items": qmd.clip(document, list(ids)),
                          "level": document.slide_level}
        self.publish_clipboard()

    def command_unclip(self):
        self.clipboard = None
        self.publish_clipboard()

    def publish_clipboard(self):
        held = self.clipboard
        if not held:
            emit("clipboard", doc="", cut=False, ids=[], text="")
            return
        emit("clipboard", doc=held["doc"], cut=held["cut"], ids=[item.node for item in held["items"]],
             text="".join(qmd.padded(item.source, "\n") for item in held["items"]))

    def paste(self, doc, document, target, where):
        held = self.clipboard
        if not held["cut"]:
            return qmd.paste(document, held["items"], target, where, level=held["level"])
        return qmd.move(document, qmd.locate(document, held["items"]), target, where)

    def command_op(self, op, doc, ids=(), target="", where="after", value="", dstDoc="", rev="", dstRev="",
                   choices=None, generation=None):
        if generation is not None and generation != self.course_generation:
            raise qmd.EditError("The project changed; this structural request expired.")
        # Sent back with the conflicts: the window asks again with what was chosen.
        request = dict(op=op, doc=doc, ids=list(ids), target=target, where=where, value=value,
                       dstDoc=dstDoc, rev=rev, dstRev=dstRev, choices=choices or {}, generation=generation)
        self.watch()
        document = self.document(doc)
        if rev and rev != document.revision:
            raise qmd.EditError("The document changed; select the slides again.")
        ids = list(ids)
        if op == "copy" and (not dstDoc or dstDoc == doc):
            _, text, selection = qmd.transfer(document, ids, document, target, where, keep=True)
            self.history.apply({doc: (document.text, text)}, op)
            self.refresh(doc)
            emit("selected", doc=doc, ids=selection, op=op)
            return self.changed(doc)
        if op == "paste":
            if not self.clipboard:
                raise qmd.EditError("Nothing has been cut or copied in the structure.")
            if self.clipboard["doc"] != doc:
                return self.paste_across(doc, document, target, where, request, choices)
        if dstDoc and dstDoc != doc:
            return self.transfer(op, doc, document, ids, dstDoc, target, where, dstRev, request, choices)
        if op == "move":
            text, selection = qmd.move(document, ids, target, where)
        elif op == "paste":
            text, selection = self.paste(doc, document, target, where)
        elif op == "duplicate":
            text, selection = qmd.duplicate(document, ids)
        elif op == "delete":
            text, selection = qmd.delete(document, ids)
        elif op == "new":
            text, selection = qmd.new_slide(document, target, value or "Nouvelle slide")
        elif op == "group":
            text, selection = qmd.group(document, ids, value)
        elif op == "hide":
            text, selection = qmd.toggle_hidden(document, ids)
        elif op == "ungroup":
            text, selection = qmd.ungroup(document, target)
        elif op == "rename":
            text, selection = qmd.rename(document, target, value)
        elif op == "duration":
            text, selection = qmd.set_duration(document, target, value)
        elif op == "describe":
            text, selection = qmd.describe(document, target, value)
        else:
            raise qmd.EditError("Unknown operation.")
        self.history.apply({doc: (document.text, text)}, op)
        self.refresh(doc)
        # What was cut is where it was wanted: it is not moved a second time.
        if op == "paste" and self.clipboard["cut"]:
            self.command_unclip()
        emit("selected", doc=doc, ids=selection, op=op)
        self.warn_exposed(document, text)
        self.changed(doc)

    def warn_exposed(self, before, after_text):
        if qmd.leading_comment(qmd.parse(after_text)) and not qmd.leading_comment(before):
            emit("notice", message="A block comment is now before the first slide, which adds an empty "
                                   "slide. Undo, or add a slide above it.")

    def plan(self, source_path, source_level, destination_path, choices):
        return resources.Plan(source_path, destination_path,
                              (source_level, self.document(destination_path).slide_level),
                              self.course, choices)

    def transfer(self, op, doc, source, ids, destination_path, target, where, revision, request, choices):
        if op not in ("move", "copy"):
            raise qmd.EditError("Only moving and copying work across documents.")
        destination = self.document(destination_path)
        if revision and revision != destination.revision:
            raise qmd.EditError("The destination changed; try again.")
        plan = self.plan(doc, source.slide_level, destination_path, choices)
        source_text, destination_text, selection = qmd.transfer(
            source, ids, destination, target, where, plan.rewrite, keep=op == "copy")
        changes = {doc: (source.text, source_text),
                   destination_path: (destination.text, destination_text)}
        if self.apply_transfer(op, plan, changes, destination_path, selection, request) and op == "move":
            self.warn_exposed(source, source_text)

    def paste_across(self, doc, document, target, where, request, choices):
        """Paste what was cut or copied in another presentation."""
        held = self.clipboard
        source_path = held["doc"]
        plan = self.plan(source_path, held["level"], doc, choices)
        if not held["cut"]:
            text, selection = qmd.paste(document, held["items"], target, where, plan.rewrite, held["level"])
            return self.apply_transfer("paste", plan, {doc: (document.text, text)}, doc, selection, request)
        if source_path not in self.files or not os.path.isfile(source_path):
            raise qmd.EditError("What was cut is gone with its presentation.")
        source = self.document(source_path)
        source_text, text, selection = qmd.transfer(
            source, qmd.locate(source, held["items"]), document, target, where, plan.rewrite)
        changes = {source_path: (source.text, source_text), doc: (document.text, text)}
        if self.apply_transfer("paste", plan, changes, doc, selection, request):
            self.command_unclip()
            self.warn_exposed(source, source_text)

    def apply_transfer(self, op, plan, changes, destination_path, selection, request):
        """Write both documents and the resources as one step; nothing while a choice is missing."""
        declare = plan.declaration()
        if plan.refusals:
            raise qmd.EditError(" ".join(plan.refusals[:3]))
        if plan.conflicts:
            emit("conflicts", request=request, destination=destination_path, files=plan.conflicts)
            return False
        self.history.apply(changes, op, copies=plan.copies, declare=declare)
        for path in changes:
            self.refresh(path)
        emit("selected", doc=destination_path, ids=selection, op=op)
        message = plan.report()
        if message:
            emit("notice", message=message)
        self.changed(*changes)
        self.relist_resources()
        return True

    def relist_resources(self):
        if self.current in self.files:
            self.command_resources(self.current)

    def command_undo(self, redo=False, generation=None):
        if generation is not None and generation != self.course_generation:
            raise qmd.EditError("The project changed; this history request expired.")
        self.watch()
        entry = self.history.step(redo, self.used_resources)
        for path in entry["changes"]:
            if path in self.files:
                self.refresh(path)
        emit("undone", docs=list(entry["changes"]), redo=redo)
        if entry["kept"]:
            emit("notice", message="Left in place, used or changed since: "
                 + ", ".join(Path(path).name for path in entry["kept"][:4]) + ".")
        self.changed(*entry["changes"])
        if entry["files"]:
            self.relist_resources()

    def used_resources(self, texts, copies, configuration):
        """Which of `copies` something would still name once `texts` are written: a presentation,
        by a reference, else any other text of their contexts, by its name. `configuration` holds
        the _quarto.yml of the step as it would be without its own entries."""
        documents = {path: text for path, (_, text) in self.files.items() if os.path.isfile(path)}
        documents.update(texts)
        roots = {project.project_root(Path(path)) for path in texts}
        return resources.used(documents) | resources.mentioned(roots, copies, configuration, set(documents))

    def command_resources(self, doc):
        """List the resources beside the document and watch their folders for changes."""
        local = Path(doc).parent
        context = project.project_root(Path(doc))
        directory = local / "content"
        if not directory.is_dir():
            shared = context / "content"
            directory = shared if shared.is_dir() else local

        # The parents also signal when the preferred content folder appears or is replaced.
        folders = list(dict.fromkeys((local, context)))
        items = project.resource_tree(directory, folders=folders)
        self.resource_watcher.watch(list(dict.fromkeys(folders)))
        emit("resources", doc=doc, root=str(directory), items=items)

    def command_import(self, doc, files, directory="", token=0):
        self.history.verify_paths([doc])
        base = Path(doc).parent
        target = Path(directory) if directory else base / "content" / "image"
        root = project.project_root(Path(doc)).resolve()
        if self.course and self.course.is_relative_to(root):
            root = self.course
        self.history.verify_paths([target])
        imported = project.import_files(files, target, root)
        self.command_resources(doc)
        if token:
            emit("markup", doc=doc, token=token,
                 text="\n\n".join(project.markup(Path(doc), path) for path in imported))
        else:
            emit("imported", doc=doc, paths=imported)
        emit("notice", message=f"Imported {len(imported)} file(s) into {os.path.relpath(target, base)}.")

    def command_markup(self, doc, path, token=0):
        emit("markup", doc=doc, token=token, text=project.markup(Path(doc), path))

    def command_completions(self, doc):
        root = project.project_root(Path(doc))
        classes, shortcodes = set(), {"video", "include", "pagebreak", "meta", "var", "kbd", "lipsum"}
        # The extensions and styles q2 would find: those from the document up to its context.
        for folder in project.context_folders(Path(doc)):
            for pattern in ("*.scss", "*.css", "style/**/*.scss", "_extensions/**/*.scss",
                            "_extensions/**/*.css"):
                for sheet in list(folder.glob(pattern))[:200]:
                    classes.update(re.findall(
                        r"(?m)^\s*(?:\.reveal\s+)?(?:[\w.-]*\s+)?\.([A-Za-z][\w-]+)\s*(?=[,{:])",
                        sheet.read_text(errors="replace")))
        # Only what this context uses: the others have their own extensions.
        for path, (_, text) in self.files.items():
            if project.project_root(Path(path)) != root:
                continue
            shortcodes.update(re.findall(r"\{\{<\s*([\w-]+)", text))
            if path == doc:
                for group in re.findall(r"\{([^{}<\n]*)\}", text):
                    classes.update(re.findall(r"(?<![\w/])\.([A-Za-z][\w-]*)", group))
        emit("completions", doc=doc, classes=sorted(classes, key=str.lower), shortcodes=sorted(shortcodes))

    def command_external(self, path):
        self.spawn(["xdg-open", str(path)])

    def command_live(self, doc, hash="", step=0):
        entry = self.renderer.decks.get(doc)
        if not entry:
            raise qmd.EditError("The presentation has not been rendered yet.")
        url = Path(entry["page"]).as_uri()
        indexes = entry["indexes"].get(hash)
        if indexes:
            horizontal, vertical, _ = entry["positions"][indexes[min(max(int(step), 0), len(indexes) - 1)]]
            url += f"#/{horizontal}" + (f"/{vertical}" if vertical else "")
        self.chromium(url, "live")

    def command_present(self, doc):
        self.watch()
        self.document(doc)
        self.current = doc
        self.renderer.present(Path(doc), self.files[doc][1])

    def show_presentation(self, page):
        # A second call would be handed to the running Chromium, its process lost: close that one.
        if self.presentation and self.presentation.poll() is None:
            self.presentation.terminate()
            try:
                self.presentation.wait(5)
            except subprocess.TimeoutExpired:
                raise qmd.EditError("Close the previous presentation first.")
        self.presentation = self.chromium(Path(page).as_uri() + "#/", "present")

    def chromium(self, url, profile, *options):
        chromium = shutil.which("chromium") or shutil.which("chromium-browser")
        if not chromium:
            raise qmd.EditError("Chromium is not installed.")
        return self.spawn([chromium, f"--user-data-dir={CACHE / profile}", "--no-first-run",
                           "--allow-file-access-from-files", *options, f"--app={url}"])

    def spawn(self, command):
        try:
            return subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
        except OSError:
            raise qmd.EditError(f"Could not start {Path(command[0]).name}.")

    def handle(self, line):
        try:
            request = json.loads(line)
            handler = getattr(self, "command_" + request.pop("cmd"))
            handler(**request)
        except qmd.EditError as error:
            emit("error", message=str(error))
        except (OSError, UnicodeError) as error:
            emit("error", message=f"File error: {error}")
        except Exception as error:          # A defect must not take the unsaved text with it.
            traceback.print_exc()
            emit("error", message=f"The request failed: {type(error).__name__}: {error}")


def prepare_assistant_store():
    """Give the atomic FileView a private file to replace, including on first launch."""
    folder = project.recovery_directory(STATE, create=True)
    try:
        descriptor = os.open("assistant-sessions.json", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW
                             | os.O_NONBLOCK, 0o600, dir_fd=folder)
        try:
            info = os.fstat(descriptor)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise OSError("Assistant state is not a regular file.")
            os.fchmod(descriptor, 0o600)
        finally:
            os.close(descriptor)
    finally:
        os.close(folder)


def main():
    CACHE.mkdir(parents=True, exist_ok=True, mode=0o700)
    workbench = Workbench()
    try:
        prepare_assistant_store()
    except OSError:
        emit("assistantStorage", available=False)
    else:
        emit("assistantStorage", available=True)
    workbench.renderer.start()
    workbench.highlighter.start()
    buffer = b""
    try:
        while True:
            watchers = (workbench.watcher, workbench.resource_watcher, workbench.extension_watcher)
            watched = [sys.stdin.fileno()] + [watcher.fileno() for watcher in watchers if watcher.fileno() >= 0]
            ready = select.select(watched, [], [], min(watcher.timeout(1.0) for watcher in watchers))[0]
            for watcher in watchers:
                if watcher.fileno() in ready:
                    watcher.read()
            if sys.stdin.fileno() in ready:
                data = os.read(sys.stdin.fileno(), 1 << 16)
                if not data:
                    break
                buffer += data
                while b"\n" in buffer:
                    line, buffer = buffer.split(b"\n", 1)
                    workbench.handle(line)
            try:
                workbench.watch()
                moves = workbench.watcher.take()
                if moves is not None:
                    workbench.rescan(moves)
                if workbench.resource_watcher.take() is not None:
                    workbench.relist_resources()
                if workbench.extension_watcher.take() is not None and workbench.course:
                    workbench.observe_extensions()
                    workbench.rescan([])
            except Exception:
                traceback.print_exc()
    finally:
        workbench.renderer.submit("stop")
        workbench.highlighter.shutdown()
        workbench.history.close()
        # Idle workers close what they hold well within this. A busy one may be waiting on q2 or
        # Chromium for minutes; leaving ends both: Chromium at the end of its pipe, q2 by its watch.
        workbench.renderer.join(1)
        workbench.highlighter.join(1)


if __name__ == "__main__":
    main()
