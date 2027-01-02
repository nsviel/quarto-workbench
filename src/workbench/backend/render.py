"""Render the whole deck with q2 and capture its slides with one persistent Chromium.

The sources are never touched: the project is mirrored into the cache and rendered there.
"""

import base64
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import stat
import time
import unicodedata

from project import RENDER_EXCLUDED, output_folder, project_root, read, recovery_directory
import contexts
import qmd
import resources

CAPTURE_WIDTH = 960
CAPTURE_VERSION = "1"


class RenderError(RuntimeError):
    pass


def image_format():
    """WebP when this Qt can show it (qt6-imageformats), else JPEG, which every Qt reads."""
    plugins = ("/usr/lib/qt6/plugins", "/usr/lib64/qt6/plugins", "/usr/lib/x86_64-linux-gnu/qt6/plugins")
    found = any(os.path.isfile(f"{directory}/imageformats/libqwebp.so") for directory in plugins)
    return ("webp", "webp") if found else ("jpeg", "jpg")


# --- Mirror and q2 -------------------------------------------------------------------------------

def inventory(source, skipped="", scope=None, refused=None, limit=100_000, extension=False):
    """(folders, {relative path: file}) of what a render may read below `source`.

    A symbolic link is followed only to what lies inside `scope`, `source` by default, and never back
    into a folder on the way to it; the others are added to `refused`.
    """
    skipped = (skipped,) if isinstance(skipped, str) else skipped
    scope = Path(os.path.realpath(scope or source))
    refused = [] if refused is None else refused
    def inside(path):
        resolved = Path(os.path.realpath(path))
        return resolved.is_relative_to(scope) and (
            not extension or not any(contexts.ignored(part) for part in resolved.relative_to(scope).parts))

    folders, files = set(), {}
    if Path(source).is_symlink() and not inside(source):
        refused.append(Path(source))
        return folders, files
    # The real folders from `source` down to each folder about to be walked.
    chains = {os.fspath(source): {os.path.realpath(source)}}
    for directory, names, found in os.walk(source, followlinks=True):
        relative = Path(directory).relative_to(source)
        chain = chains.pop(directory)
        descend = []
        for name in names:
            path = os.path.join(directory, name)
            if (name in RENDER_EXCLUDED or (extension and contexts.ignored(name))
                    or (relative / name).as_posix() in skipped):
                continue
            real = os.path.realpath(path)
            if os.path.islink(path) and (real in chain or not inside(real)):
                refused.append(Path(path))
                continue
            chains[path] = chain | {real}
            descend.append(name)
        names[:] = descend
        folders.add(relative)
        for name in found:
            if extension and contexts.ignored(name):
                continue
            path = Path(directory) / name
            if path.is_symlink() and not inside(path):
                refused.append(path)
            elif path.is_file():
                files[relative / name] = path
        # Links between sibling folders multiply the ways through them without making a loop.
        if len(folders) + len(files) > limit:
            raise RenderError("This project has too many files to be mirrored for rendering; "
                              "check its symbolic links.")
    return folders, files


def lone_inventory(document, refused=None):
    """The same for a document without a project: itself, the folders and loose files beside it that
    it can reasonably refer to, and whatever else it names at or below its folder."""
    root = document.parent
    refused = [] if refused is None else refused
    scope = Path(os.path.realpath(root))
    folders, files = {Path(".")}, {Path(document.name): document}

    def allowed(path):
        if Path(os.path.realpath(path)).is_relative_to(scope):
            return True
        refused.append(path)
        return False

    for name in ("content", "image", "images", "style"):
        if (root / name).is_dir():
            below, found = inventory(root / name, scope=scope, refused=refused)
            folders.update(name / folder for folder in below)
            files.update({name / relative: path for relative, path in found.items()})
    files.update({Path(item.name): item for item in root.iterdir()
                  if item.is_file() and item.suffix in (".css", ".scss", ".js", ".png", ".jpg", ".svg")
                  and allowed(item)})
    pending = [document]
    while pending:
        source = pending.pop()
        try:
            named = resources.named(read(source))
        except (OSError, UnicodeError):
            continue
        for reference in named:
            path = Path(os.path.normpath(source.parent / reference))
            if not path.is_relative_to(root) or path == root or not path.is_file():
                continue
            relative = path.relative_to(root)
            if relative.parts[0] == "_extensions" or not allowed(path):
                continue
            if relative not in files:
                files[relative] = path
                folders.update(relative.parents)
                if path.suffix == ".qmd":
                    pending.append(path)
    return folders, files


def extension_inventory(physical, refused=None):
    if physical is not None:
        return inventory(physical, refused=refused, extension=True)
    return set(), {}


def with_extensions(folders, files, extension):
    below, found = extension
    folders.update("_extensions" / folder for folder in below)
    files.update({"_extensions" / relative: origin for relative, origin in found.items()})
    if len(folders) + len(files) > 100_000:
        raise RenderError("This project has too many files to be mirrored for rendering.")
    return folders, files


def copy_extension(origin, target, physical, expected):
    """Keep the original inventory boundary even if an extension link is replaced during sync."""
    resolved = origin.resolve(strict=True)
    if (not resolved.is_relative_to(physical)
            or any(contexts.ignored(part) for part in resolved.relative_to(physical).parts)):
        raise RenderError("An extension file left its allowed directory during rendering.")
    directory = recovery_directory(resolved.parent)
    try:
        descriptor = os.open(resolved.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        try:
            status = os.fstat(descriptor)
            expected_revision = (expected.st_dev, expected.st_ino, expected.st_size, expected.st_ctime_ns)
            revision = (status.st_dev, status.st_ino, status.st_size, status.st_ctime_ns)
            if not stat.S_ISREG(status.st_mode) or revision != expected_revision:
                raise RenderError("An extension file changed during rendering.")
            shutil.copy2(f"/proc/self/fd/{descriptor}", target)
        finally:
            os.close(descriptor)
    finally:
        os.close(directory)


def sync(folders, files, target, outputs=(), limit=3 << 30, refresh_extensions=False, extension_root=None):
    """Make `target` mirror these folders and files, copying only what changed.

    Whatever else it holds is removed, except generated folders and the `outputs` of the render.
    """
    statuses, size = {}, 0
    for relative, origin in files.items():
        try:
            statuses[relative] = origin.stat()
        except OSError:
            continue
        size += statuses[relative].st_size
        if size > limit:
            raise RenderError("This project is too large to be mirrored for rendering.")
    # What disappeared, or turned from a file into a folder or back, goes before anything is copied.
    for directory, names, found in os.walk(target):
        relative = Path(directory).relative_to(target)
        descend = []
        for name in names:
            if name in RENDER_EXCLUDED or name == ".quarto" or (relative / name).as_posix() in outputs:
                continue
            if (Path(directory) / name).is_symlink():
                (Path(directory) / name).unlink()     # nothing is ever written through a link
            elif relative / name in folders:
                descend.append(name)
            else:
                shutil.rmtree(Path(directory) / name)
        names[:] = descend
        for name in found:
            if relative / name not in statuses and (relative / name).as_posix() not in outputs:
                (Path(directory) / name).unlink()
    for folder in sorted(folders):
        (target / folder).mkdir(parents=True, exist_ok=True)
    for relative, status in statuses.items():
        copy = target / relative
        if copy.is_symlink():
            copy.unlink()
        try:
            current = copy.stat()
            # A source changed after it was copied has a later change time, whatever its size and
            # modification time say.
            if (not (refresh_extensions and relative.parts[0] == "_extensions")
                    and current.st_size == status.st_size and current.st_mtime_ns == status.st_mtime_ns
                    and status.st_ctime_ns <= current.st_ctime_ns):
                continue
            copy.unlink()           # it may be read-only, as its source was
        except FileNotFoundError:
            pass
        try:
            if extension_root and relative.parts[0] == "_extensions":
                copy_extension(files[relative], copy, extension_root, status)
            else:
                shutil.copy2(files[relative], copy)
        except FileNotFoundError:
            continue                # removed meanwhile, such as the temporary file of a save


def executable_cells(text):
    return bool(re.search(r"(?m)^\s*(?:`{3,}|~{3,})\s*\{[A-Za-z]", text))


# Runs the command beside a watch on standard input, in a process group of their own: when the other
# end of that pipe closes, however the backend ended (it may be killed), the group is killed with all
# the command had started.
WATCHED = ('exec 3<&0; "$@" </dev/null 3<&- & job=$!; '
           '{ read -r _; kill -KILL 0; } <&3 >/dev/null 2>&1 3<&- & watch=$!; '
           'wait $job; status=$?; kill $watch 2>/dev/null; exit $status')


def watched(arguments, cwd, timeout):
    """`subprocess.run`, for a command that must not outlive this process."""
    read, write = os.pipe()     # not inheritable: only this process holds the writing end
    try:
        process = subprocess.Popen(["sh", "-c", WATCHED, "sh", *arguments], cwd=cwd, stdin=read,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                   errors="replace", start_new_session=True)
        try:
            output, errors = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise
    finally:
        os.close(read)
        os.close(write)
    return subprocess.CompletedProcess(arguments, process.returncode, output, errors)


def q2_render(document, mirrors, source=None, on_start=lambda: None, on_extensions=lambda digest: None):
    """Return (html path, log, executed, mirrored source). Raise RenderError with the log on failure.

    Code cells run only when `source` is given and is what the copy to be rendered holds.
    --no-execute concerns cells alone: the scripts, filters and extensions of a project always run.
    """
    command = shutil.which("q2") or str(Path.home() / ".local/bin/q2")
    if not os.access(command, os.X_OK):
        raise RenderError("Quarto 2 (q2) is not installed: expected it on PATH or in ~/.local/bin.")
    root = project_root(document)
    configured = (root / "_quarto.yml").is_file()
    # One mirror per project, shared by its presentations; one per document without a project.
    target = mirrors / hashlib.sha256(str(root if configured else document).encode()).hexdigest()[:16]
    target.mkdir(parents=True, exist_ok=True, mode=0o700)
    relative = document.relative_to(root)
    refused = []
    physical = contexts.extensions(root)
    if physical is None and (root / "_extensions").is_symlink():
        refused.append(root / "_extensions")
    extension = extension_inventory(physical, refused)
    extension_before = (physical, contexts.fingerprint(extension[1]))
    extension_stamp = target.with_suffix(".extensions")
    try:
        previous_extension = extension_stamp.read_text()
    except OSError:
        previous_extension = ""
    extension_version = repr(extension_before)
    refresh_extensions = previous_extension != extension_version
    extension_stamp.unlink(missing_ok=True)
    if configured:
        skipped = output_folder(root)
        if relative.is_relative_to(skipped or "_qwb"):
            skipped = ""
        folders, files = inventory(root, (skipped, "_extensions"), refused=refused)
        with_extensions(folders, files, extension)
        files[relative] = document      # the one asked for, wherever it really is
        sync(folders, files, target, refresh_extensions=refresh_extensions, extension_root=physical)
        page = target / "_qwb" / relative.with_suffix(".html")
    else:
        page = target / relative.with_suffix(".html")
        sync(*with_extensions(*lone_inventory(document, refused), extension), target,
             outputs={page.name, f"{document.stem}_files"}, refresh_extensions=refresh_extensions,
             extension_root=physical)
    current_extension = contexts.extensions(root)
    extension_after = (current_extension, contexts.fingerprint(extension_inventory(current_extension)[1]))
    if extension_before != extension_after:
        extension_stamp.unlink(missing_ok=True)
        raise RenderError("Extensions changed while preparing the render. The next render will use the new revision.")
    extension_stamp.write_text(extension_version)
    on_extensions(extension_before[1])
    previous = page.stat().st_mtime_ns if page.is_file() else 0
    mirrored_source = read(target / relative)
    execute = source is not None and mirrored_source == source
    arguments = [command, "render", str(relative), "--color", "never"]
    if configured:
        arguments += ["--output-dir", "_qwb"]
    if not execute:
        arguments.append("--no-execute")
    on_start()
    try:
        process = watched(arguments, target, 600 if execute else 120)
    except subprocess.TimeoutExpired:
        raise RenderError("The render took too long and was stopped.")
    log = (process.stdout + process.stderr).replace(str(target), str(root)).strip()
    if refused:
        # Said first: it is the likely cause of a resource q2 then does not find.
        names = sorted({os.path.relpath(path, root) for path in refused})
        more = f" and {len(names) - 5} more" if len(names) > 5 else ""
        log = (f"Not copied for rendering, symbolic links leading outside the project or back into "
               f"it: {', '.join(names[:5])}{more}.\n{log}").strip()
    if process.returncode or not page.is_file() or page.stat().st_mtime_ns == previous:
        raise RenderError(log or "q2 did not produce a page.")
    return page, log, execute, mirrored_source


# --- Chromium over the DevTools pipe --------------------------------------------------------------

class Browser:
    def __init__(self, profile, log):
        chromium = shutil.which("chromium") or shutil.which("chromium-browser")
        if not chromium:
            raise RenderError("Chromium is not installed; thumbnails are unavailable.")
        profile.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.log = open(log, "w")
        arguments = [chromium, "--headless=new", "--remote-debugging-pipe", "--no-first-run",
                     "--no-default-browser-check", f"--user-data-dir={profile}",
                     "--allow-file-access-from-files", "--mute-audio", "--hide-scrollbars",
                     "--disable-extensions", "--disable-sync", "--enable-unsafe-swiftshader",
                     "--disable-background-timer-throttling", "about:blank"]
        # The DevTools pipe uses descriptors 3 (commands) and 4 (replies).
        self.process = subprocess.Popen(
            ["sh", "-c", 'exec "$@" 3<&0 4>&1 </dev/null >&2', "sh", *arguments],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log)
        self.buffer = b""
        self.identifier = 0
        self.session = ""
        target = self.call("Target.createTarget", url="about:blank")["targetId"]
        self.session = self.call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
        self.call("Page.enable")

    def alive(self):
        return self.process.poll() is None

    def message(self, deadline):
        while b"\0" not in self.buffer:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise RenderError("Chromium stopped answering.")
            data = os.read(self.process.stdout.fileno(), 1 << 20)
            if not data:
                raise RenderError("Chromium exited.")
            self.buffer += data
        line, self.buffer = self.buffer.split(b"\0", 1)
        return json.loads(line)

    def call(self, method, timeout=30, **params):
        self.identifier += 1
        request = {"id": self.identifier, "method": method, "params": params}
        if self.session:
            request["sessionId"] = self.session
        try:
            self.process.stdin.write(json.dumps(request).encode() + b"\0")
            self.process.stdin.flush()
        except OSError:
            raise RenderError("Chromium exited.")
        deadline = time.monotonic() + timeout
        while True:
            reply = self.message(deadline)
            if reply.get("id") == self.identifier:
                if "error" in reply:
                    raise RenderError(f"{method}: {reply['error'].get('message')}")
                return reply.get("result", {})

    def evaluate(self, expression, timeout=30):
        result = self.call("Runtime.evaluate", timeout=timeout, expression=expression,
                           awaitPromise=True, returnByValue=True)
        if "exceptionDetails" in result:
            raise RenderError(result["exceptionDetails"].get("exception", {}).get("description", "script error"))
        return result["result"].get("value")

    def close(self):
        if self.alive():
            try:
                self.session = ""
                self.call("Browser.close", timeout=3)
                self.process.wait(3)
            except (RenderError, subprocess.TimeoutExpired):
                self.process.kill()
                self.process.wait()
        self.process.stdin.close()
        self.process.stdout.close()
        self.log.close()


READY = """new Promise((resolve, reject) => {
  const start = Date.now();
  (function poll() {
    if (document.readyState === 'complete' && window.Reveal && Reveal.isReady()) return resolve(true);
    if (Date.now() - start > 15000) return reject(new Error('Reveal did not start'));
    setTimeout(poll, 20);
  })();
})"""

DESCRIBE = """(() => {
  const clean = slide => {
    const copy = slide.cloneNode(true);
    for (const node of [copy, ...copy.querySelectorAll('*')]) {
      node.classList.remove('past', 'present', 'future', 'visible', 'current-fragment');
      for (const name of ['hidden', 'aria-hidden', 'data-fragment-index', 'data-previous-indices',
                          'data-loaded', 'data-lazy-loaded']) node.removeAttribute(name);
    }
    copy.removeAttribute('style');
    // Identifiers of untitled slides depend on their position, not on what is shown.
    copy.removeAttribute('id');
    return copy.outerHTML;
  };
  let legend = '';
  return Reveal.getSlides().map(slide => {
    const at = Reveal.getIndices(slide);
    const heading = slide.querySelector(':scope > h1, :scope > h2') || slide.querySelector('h1, h2');
    legend = slide.getAttribute('legend') || slide.dataset.legend || legend;
    const fragments = [...slide.querySelectorAll('.fragment')];
    const steps = new Set(fragments.map(fragment => fragment.getAttribute('data-fragment-index') ?? fragment));
    return {h: at.h, v: at.v || 0, id: slide.id || '', title: heading ? heading.textContent : '',
            quiz: slide.dataset.quizNumber || '', html: clean(slide), legend,
            fragments: steps.size};
  });
})()"""


# A capture shows the slide as it settles: transitions end at once, and what an effect draws over the
# whole page, such as confetti, is not part of it.
STILL = """(() => {
  const style = document.createElement('style');
  style.textContent = '*, *::before, *::after { transition: none !important; } '
    + 'body > canvas { display: none !important; }';
  document.head.appendChild(style);
})()"""


def show(h, v, fragment):
    return """(async () => {
  Reveal.slide(%d, %d, %d);
  const slide = Reveal.getCurrentSlide();
  const wait = ms => new Promise(done => setTimeout(done, ms));
  const media = [...slide.querySelectorAll('img')].filter(image => !image.complete)
    .map(image => new Promise(done => { image.onload = image.onerror = done; }));
  const background = Reveal.getSlideBackground(slide);
  const painted = background?.querySelector('.slide-background-content')?.style.backgroundImage ?? '';
  for (const found of painted.matchAll(/url\\("([^"]*)"\\)/g)) {
    const image = new Image();
    image.src = found[1];
    media.push(image.decode().catch(() => {}));
  }
  await Promise.race([Promise.all([document.fonts.ready, ...media]), wait(3000)]);
  for (const video of slide.querySelectorAll('video')) video.pause();
  // What draws itself after loading gets a moment; a slide of text and pictures is ready.
  const live = 'video, iframe, canvas';
  await wait(slide.querySelector(live) || background?.querySelector(live) ? 180 : 30);
  await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
})()""" % (h, v, fragment)


class Deck:
    """One loaded presentation in the persistent browser."""

    def __init__(self, browser, page):
        self.browser, self.page = browser, page
        self.size = (0, 0)
        self.load(1920, 1080)
        config = browser.evaluate("[Reveal.getConfig().width, Reveal.getConfig().height]")
        width, height = (value if isinstance(value, int) and 200 <= value <= 8000 else default
                         for value, default in zip(config, (1050, 700)))
        if (width, height) != (1920, 1080):
            self.load(width, height)
        browser.evaluate("Reveal.configure({transition: 'none', backgroundTransition: 'none', "
                         "controls: false, progress: false, autoAnimate: false, autoSlide: 0, "
                         "slideNumber: false, "
                         "hash: false, history: false})")
        browser.evaluate(STILL)
        self.slides = browser.evaluate(DESCRIBE)

    def load(self, width, height):
        self.size = (width, height)
        self.browser.call("Emulation.setDeviceMetricsOverride", width=width, height=height,
                          deviceScaleFactor=CAPTURE_WIDTH / width, mobile=False)
        self.browser.call("Page.navigate", url="about:blank")
        self.browser.call("Page.navigate", url=self.page.as_uri())
        self.browser.evaluate(READY)

    def capture(self, index, path, fragment=999):
        slide = self.slides[index]
        self.browser.evaluate(show(slide["h"], slide["v"], fragment))
        data = self.browser.call("Page.captureScreenshot", format=image_format()[0], quality=85)["data"]
        temporary = path.with_suffix(".part")
        temporary.write_bytes(base64.b64decode(data))
        temporary.replace(path)

    def keys(self, extension_revision=""):
        """Cache key of each slide: what the page declares plus the files the slide shows."""
        head = self.page.read_text(errors="replace").split("</head>")[0]
        shared = hashlib.sha256(f"{CAPTURE_VERSION}{extension_revision}{self.size}{head}".encode()).digest()
        result = []
        for slide in self.slides:
            digest = hashlib.sha256(shared + slide["html"].encode() + slide["legend"].encode())
            for name in re.findall(r"(?:src|data-src|data-background(?:-image|-video)?)=\"([^\"]+)\"|"
                                   r"url\((?:&quot;|['\"])?([^'\")&]+)", slide["html"]):
                path = self.page.parent / (name[0] or name[1]).split("?")[0]
                try:
                    status = path.stat()
                    digest.update(f"{path.name}:{status.st_size}:{status.st_mtime_ns}".encode())
                except (OSError, ValueError):
                    pass
            result.append(digest.hexdigest()[:24])
        return result


# --- Matching rendered slides with source slides --------------------------------------------------

def normalized(title):
    text = unicodedata.normalize("NFKC", title).lower()
    return "".join(character for character in text if character.isalnum())


def align(document, rendered):
    """Map rendered slide indexes to source node ids. Return (mapping, exact)."""
    groups = []
    for index, slide in enumerate(rendered):
        if slide["quiz"] and groups and rendered[groups[-1][-1]]["quiz"] == slide["quiz"]:
            groups[-1].append(index)
        else:
            groups.append([index])
    mapping = {}
    if groups and rendered[groups[0][0]]["id"] == "title-slide":
        mapping["title"] = groups.pop(0)
    nodes = [node for node in document.slides() if not node.hidden]

    def source_key(node):
        return "quiz" if node.quiz else normalized(node.title)

    def deck_key(group):
        first = rendered[group[0]]
        return "quiz" if first["quiz"] else normalized(first["title"])

    matcher = difflib.SequenceMatcher(None, [source_key(node) for node in nodes],
                                      [deck_key(group) for group in groups], autojunk=False)
    exact = len(nodes) == len(groups)
    if exact:
        pairs = list(zip(nodes, groups))
    else:
        pairs = []
        for tag, i1, i2, j1, j2 in matcher.get_opcodes():
            if tag == "equal" or tag == "replace" and i2 - i1 == j2 - j1:
                pairs += zip(nodes[i1:i2], groups[j1:j2])
    for node, group in pairs:
        mapping[node.id] = group
    # q2 renders comments written before the first slide as an empty one; that is not a mismatch.
    if not exact and qmd.leading_comment(document):
        exact = len(groups) == len(nodes) + 1
        if exact:
            mapping.update({node.id: group for node, group in zip(nodes, groups[1:])})
    return mapping, exact
