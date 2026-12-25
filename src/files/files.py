"""File operations of the local provider. Listing stays in QML (FolderListModel).

`files.py probe PATH` prints one JSON line about a directory. `files.py run` reads one JSON
request on stdin and prints JSON lines: progress, then a single result. Nothing is ever
overwritten: every final name is created atomically and only if it does not exist.
"""
import errno
import hashlib
import json
import os
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import unquote, urlsplit

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # -I leaves it out.
import drive  # noqa: E402
import journal  # noqa: E402
import safety  # noqa: E402
from safety import CHUNK, remove_tree, rename_noreplace  # noqa: E402

CLIP_TYPE = "x-special/gnome-copied-files"  # Shared with Nemo.
OPEN_LIMIT = 20
JOB = None      # The journal record of the operation, in a detached worker.


class Cancelled(BaseException):
    pass


def emit(value):
    if JOB and "progress" in value:
        JOB.progress(value["progress"])
    else:
        print(json.dumps(value), flush=True)


def reason(error):
    return getattr(error, "strerror", None) or str(error)


def editor():
    """Zed, on the PATH or installed for this account."""
    for name in ("zed", "zeditor"):
        executable = shutil.which(name) or shutil.which(os.path.expanduser("~/.local/bin/" + name))
        if executable:
            return executable
    return None


def probe(path):
    path = os.path.abspath(os.path.expanduser(path))
    links = {}
    try:
        with os.scandir(path) as entries:
            for entry in entries:
                if entry.is_symlink():
                    try:
                        entry.stat()
                        links[entry.name] = "link"
                    except OSError:
                        links[entry.name] = "broken"
    except OSError as error:
        return {"path": path, "error": reason(error)}
    return {"path": path, "error": "", "links": links,
            "writable": os.access(path, os.W_OK | os.X_OK),
            "tools": {"clipboard": bool(shutil.which("wl-copy") and shutil.which("wl-paste")),
                      "trash": bool(shutil.which("gio")), "open": bool(shutil.which("gio")),
                      "terminal": bool(shutil.which("kitty")),
                      "editor": bool(editor()),
                      "archives": bool(shutil.which("ratarmount")
                                       and os.access(os.path.expanduser("~/.local/bin/dotfiles-archive"), os.X_OK))}}


def candidates(name, directory):
    yield name
    stem, suffix = (name, "") if directory else os.path.splitext(name)
    if stem.endswith(".tar"):
        stem, suffix = stem[:-4], ".tar" + suffix
    number = 1
    while True:
        yield f"{stem} (copy{'' if number == 1 else f' {number}'}){suffix}"
        number += 1


class Progress:
    def __init__(self):
        self.bytes = 0
        self.name = ""
        self.last = 0.0
        self.manifest = None    # A dict asks for a verified, durable copy, and records it.
        self.published = False  # The item under way has its final name.

    def add(self, size):
        self.bytes += size
        if time.monotonic() - self.last > 0.2:
            self.last = time.monotonic()
            emit({"progress": {"name": self.name, "bytes": self.bytes}})


def copy_entry(source, target, progress):
    """Copy a tree. With progress.manifest, each file is written to the device, read back and
    compared, and the source must not change while it is read."""
    info = os.lstat(source)
    verify = progress.manifest is not None
    if stat.S_ISLNK(info.st_mode):
        link = os.readlink(source)
        os.symlink(link, target)
        if verify:
            progress.manifest[source] = safety.state_of(info, link)
        return
    if stat.S_ISDIR(info.st_mode):
        os.mkdir(target, 0o700)
        if verify:
            progress.manifest[source] = safety.state_of(info)
        with os.scandir(source) as entries:
            for entry in entries:
                copy_entry(entry.path, os.path.join(target, entry.name), progress)
        shutil.copystat(source, target)
        if verify:
            safety.sync_directory(target)
    elif stat.S_ISREG(info.st_mode):
        checksum = hashlib.blake2b()
        with open(source, "rb") as reader, open(target, "xb") as writer:
            before = safety.state_of(os.fstat(reader.fileno()))
            while chunk := reader.read(CHUNK):
                writer.write(chunk)
                if verify:
                    checksum.update(chunk)
                progress.add(len(chunk))
            if verify:
                writer.flush()
                os.fsync(writer.fileno())
                if safety.state_of(os.fstat(reader.fileno())) != before:
                    raise safety.Uncertain("changed while being copied")
        if verify:
            if safety.digest(target, uncached=True) != checksum.digest():
                raise safety.Uncertain("the copy differs from the original")
            progress.manifest[source] = before[:6] + (checksum.digest(),)
        shutil.copystat(source, target)
    else:
        raise OSError(errno.EINVAL, "Special files cannot be copied", source)


def staging_folder(directory, source):
    """A hidden folder of the destination, recorded before it exists."""
    path = os.path.join(directory, safety.PARTIAL + secrets.token_hex(8))
    if JOB:
        JOB.staging(path, source)
    os.mkdir(path, 0o700)
    return path


def publish_copy(source, directory, names, progress):
    """Copy under a hidden temporary name, then give it the first free final name. Returns it."""
    staging = staging_folder(directory, source)
    keep = False
    try:
        partial = os.path.join(staging, "item")
        copy_entry(source, partial, progress)
        # A read-only directory cannot change parent: lift its mode for the rename.
        mode = None
        if not os.path.islink(partial) and os.path.isdir(partial):
            mode = stat.S_IMODE(os.stat(partial).st_mode)
            os.chmod(partial, mode | stat.S_IWUSR)
        for name in names:
            final = os.path.join(directory, name)
            try:
                rename_noreplace(partial, final)
            except FileExistsError:
                continue
            if mode is not None:
                os.chmod(final, mode)
            progress.published = True
            if progress.manifest is not None:
                safety.sync_directory(directory)
            return final
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST))
    except (OSError, RecursionError) as error:
        # The source disappears or fails: what was copied may be all that is left.
        item = os.path.join(staging, "item")
        keep = (safety.source_lost(source, error) and os.path.lexists(item)
                and not safety.redundant(item, source))
        if keep:
            raise OSError(errno.EIO, f"{reason(error)}; the partial copy is kept in {staging}") from None
        raise
    finally:
        if not keep:
            remove_tree(staging)


def move_across(source, directory, names, progress):
    """Move to another filesystem: the source goes only once its copy is proven."""
    progress.manifest = {}
    try:
        publish_copy(source, directory, names, progress)
        safety.remove_source(source, progress.manifest, JOB.removal if JOB else lambda *_: None)
    finally:
        progress.manifest = None


def clear_clipboard(request):
    """After a cut: only if the clipboard still holds what was pasted."""
    result = subprocess.run(["wl-paste", "--no-newline", "--type", request["clear"]["type"]],
                            capture_output=True, timeout=10, check=False)
    if result.stdout.decode(errors="surrogateescape") == request["clear"]["text"]:
        subprocess.run(["wl-copy", "--clear"], check=False, timeout=5)


# The rules on existing names, for local and Drive transfers alike.
def conflicts(items, exists):
    """Names that need an answer before anything is written, from (name, is already there)."""
    seen, found = set(), []
    for name, here in items:
        # A copy beside its original is a duplicate request, not a conflict.
        if not here and (name in seen or exists(name)):
            found.append(name)
        seen.add(name)
    return found


def left_out(policy, here, taken):
    """Whether the policy leaves an item whose name is taken; "ask" refuses it."""
    if here or not taken or policy == "keep":
        return False
    if policy == "skip":
        return True
    raise FileExistsError(errno.EEXIST, "Already exists")


def conclude(request, done, skipped, errors):
    """A cut is over only if everything moved: then the clipboard may be emptied."""
    if request.get("clear") and request["op"] == "move" and done and not errors and not skipped:
        clear_clipboard(request)
    return {"done": done, "skipped": skipped, "errors": errors}


def transfer(request):
    """Copy or move request["sources"] into request["target"].

    Policy for existing names: "ask" changes nothing and reports them, "keep" adds a
    "(copy)" suffix, "skip" leaves those items. Directories are never merged.
    """
    move = request["op"] == "move"
    target = request["target"]
    policy = request.get("policy", "ask")
    if not os.path.isdir(target):
        return {"errors": ["The destination is not a folder"]}

    sources = []
    for source in request["sources"]:
        source = os.path.normpath(source)
        here = os.path.realpath(os.path.dirname(source)) == os.path.realpath(target)
        if not (move and here):
            sources.append((source, here))
    def exists(name):
        return os.path.lexists(os.path.join(target, name))

    if policy == "ask":
        if found := conflicts([(os.path.basename(source), here) for source, here in sources], exists):
            return {"conflicts": found, "request": request}

    done, skipped, errors = 0, 0, []
    progress = Progress()
    for source, here in sources:
        name = os.path.basename(source)
        progress.name = name
        progress.published = False
        try:
            if not name:
                raise OSError(errno.EINVAL, "This folder cannot be copied")
            directory = stat.S_ISDIR(os.lstat(source).st_mode)
            if directory:
                real, into = os.path.realpath(source), os.path.realpath(target)
                if into == real or into.startswith(real + os.sep):
                    raise OSError(errno.EINVAL, "Cannot copy a folder into itself")
            keep = policy == "keep" or here
            if left_out(policy, here, exists(name)):
                skipped += 1
                continue
            names = candidates(name, directory) if keep else iter([name])
            if not move:
                publish_copy(source, target, names, progress)
            else:
                parent = os.path.dirname(source)
                if not os.access(parent, os.W_OK | os.X_OK):
                    raise PermissionError(errno.EACCES, "The source folder is read-only")
                try:
                    for candidate in names:
                        try:
                            rename_noreplace(source, os.path.join(target, candidate))
                            break
                        except FileExistsError:
                            if not keep:
                                raise
                except OSError as error:
                    if error.errno != errno.EXDEV:
                        raise
                    try:
                        move_across(source, target, candidates(name, directory) if keep else [name], progress)
                    except OSError as left:
                        # Was the copy published? Then the move is incomplete, not failed.
                        if not progress.published:
                            raise
                        errors.append(f"{name}: copied, but the original remains ({reason(left)})")
            done += 1
            if JOB:
                JOB.done(name)
        except Cancelled:
            if move and progress.published and os.path.lexists(source):
                errors.append(f"{name}: copied, but the original remains (cancelled)")
            return {"cancelled": True, "done": done, "errors": errors}
        except (OSError, RecursionError) as error:
            errors.append(f"{name}: {reason(error)}")
    return conclude(request, done, skipped, errors)


def valid_name(name):
    if not name or name in (".", "..") or "/" in name or "\0" in name:
        raise OSError(errno.EINVAL, "Invalid name")
    return name


def command(arguments, **options):
    """Run a tool without keeping a pipe that a launched application could inherit."""
    with tempfile.TemporaryFile() as log:
        status = subprocess.run(arguments, stdout=subprocess.DEVNULL, stderr=log,
                                start_new_session=True, timeout=60, **options).returncode
        log.seek(0)
        message = log.read(4000).decode(errors="replace").strip()
    return "" if status == 0 else message or f"{arguments[0]} failed ({status})"


def trash(sources):
    errors = []
    for start in range(0, len(sources), 200):
        if message := command(["gio", "trash", "--", *sources[start:start + 200]]):
            errors += message.splitlines()[:5]
    return {"errors": errors[:5]}


def application_environment():
    """What a launched application must not inherit from the shell."""
    return {key: value for key, value in os.environ.items()
            if key not in ("QML_IMPORT_PATH", "QML2_IMPORT_PATH")}


def open_files(sources):
    environment = application_environment()
    errors = [message for source in sources[:OPEN_LIMIT]
              if (message := command(["gio", "open", source], env=environment))]
    return {"errors": errors[:5] + not_opened(sources, OPEN_LIMIT)}


def not_opened(sources, limit):
    left = len(sources) - limit
    return [f"{left} more file(s) not opened: at most {limit} at a time"] if left > 0 else []


def open_terminal(directory):
    """A Kitty window of its own, started in the folder."""
    if not os.path.isdir(directory) or not os.access(directory, os.X_OK):
        return {"errors": ["This folder cannot be opened"]}
    message = command(["kitty", "--detach", "--start-as=normal", "--directory", directory],
                      env=application_environment(), stdin=subprocess.DEVNULL)
    return {"errors": message.splitlines()[:5]}


def open_editor(paths):
    """Zed as from a shell: it chooses the window according to its own settings."""
    executable = editor()
    if not executable:
        return {"errors": ["Zed is unavailable"]}
    message = command([executable, *paths], env=application_environment(), stdin=subprocess.DEVNULL)
    return {"errors": message.splitlines()[:5]}


def copy_text(lines):
    subprocess.run(["wl-copy", "--type", "text/plain"],
                   input="\n".join(lines).encode(errors="surrogateescape"),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=10)
    return {"errors": []}


def clip(request):
    remote = any(drive.is_ref(source) for source in request["sources"])
    lines = ["cut" if request.get("cut") else "copy",
             *(source if remote else Path(source).as_uri() for source in request["sources"])]
    # Only CLIPBOARD, and only on an explicit copy or cut. PRIMARY is left alone.
    subprocess.run(["wl-copy", "--type", drive.CLIP_TYPE if remote else CLIP_TYPE], input="\n".join(lines).encode(),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=10)
    return {"errors": []}


def local_paths(uris):
    """Local paths and Drive references among dropped or copied URIs."""
    result = []
    for uri in uris:
        if drive.is_ref(uri):
            result.append(uri.strip())
            continue
        parts = urlsplit(uri.strip())
        if parts.scheme == "file" and parts.netloc in ("", "localhost") and parts.path:
            result.append(unquote(parts.path, errors="surrogateescape"))
    return result


def paste(request):
    def read(*arguments):
        return subprocess.run(["wl-paste", *arguments], capture_output=True, timeout=10,
                              check=False).stdout.decode(errors="surrogateescape")

    types = read("--list-types").split()
    kind = next((kind for kind in (drive.CLIP_TYPE, CLIP_TYPE, "text/uri-list") if kind in types), None)
    lines = read("--no-newline", "--type", kind).splitlines() if kind else []
    cut = bool(lines) and lines[0] == "cut"
    held = {"type": kind, "text": "\n".join(lines)} if cut else None
    sources = local_paths(lines)
    if not sources:
        return {"errors": ["The clipboard holds no files"]}
    return dispatch(dict(request, op="move" if cut else "copy", sources=sources,
                         policy="ask", clear=held))


def mounted_archive(source):
    """Archive mounts are read-only: what leaves them is a copy."""
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    return bool(runtime) and source.startswith(os.path.join(runtime, "dotfiles", "archives") + os.sep)


def dispatch(request):
    """A copy or move goes to Drive as soon as one of its ends is there."""
    if request["op"] == "move" and any(map(mounted_archive, request["sources"])):
        request = dict(request, op="copy", clear=None)
    if JOB:     # A paste or a drop only now knows its sources.
        JOB.data.update(sources=request["sources"])
        JOB.save()
    if drive.is_ref(request["target"]) or any(map(drive.is_ref, request["sources"])):
        return drive.transfer(request, sys.modules[__name__])
    return transfer(request)


def run(request):
    """The result tells whether Proton Drive was reached: its listings are only then outdated."""
    drive.reached = False
    return dict(perform(request), drive=drive.reached)


def perform(request):
    op = request["op"]
    try:
        if op in ("copy", "move"):
            return dispatch(request)
        if op == "drop":
            sources, target = local_paths(request["urls"]), request["target"]
            # A drag never moves between this computer and Drive: cut and paste does.
            move = request.get("move") and all(drive.is_ref(source) == drive.is_ref(target)
                                               for source in sources)
            return dispatch(dict(request, op="move" if move else "copy", sources=sources,
                                 policy="ask"))
        if op == "paste":
            return paste(request)
        if op == "clip":
            return clip(request)
        if op == "text":
            return copy_text(request["lines"])
        if op == "editor":
            return open_editor(request["sources"])
        if (any(map(drive.is_ref, request.get("sources", [])))
                or drive.is_ref(request.get("target", ""))):
            return drive.operate(request, sys.modules[__name__])
        if op == "trash":
            return trash(request["sources"])
        if op == "open":
            return open_files(request["sources"])
        if op == "terminal":
            return open_terminal(request["target"])
        if op == "mkfile":
            # O_EXCL: an existing name, even a broken link, is never opened or replaced.
            os.close(os.open(os.path.join(request["target"], valid_name(request["name"])),
                             os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666))
        elif op == "mkdir":
            os.mkdir(os.path.join(request["target"], valid_name(request["name"])))
        elif op == "rename":
            source = request["sources"][0]
            target = os.path.join(os.path.dirname(source), valid_name(request["name"]))
            if target != source:
                rename_noreplace(source, target)
        else:
            return {"errors": ["Unknown operation"]}
        return {"errors": []}
    except (OSError, subprocess.SubprocessError) as error:
        return {"errors": [reason(error)]}


def cancel(*_):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)  # Let the cleanup finish.
    raise Cancelled


def work(request, record):
    """The body of a detached operation."""
    global JOB
    JOB = record
    try:
        return run(request)
    except Cancelled:
        return {"cancelled": True, "errors": []}


def main(arguments):
    # `jobs`, `follow`, `cancel` and `ack` take the journal folders, then the operation.
    if arguments[:1] == ["probe"] and len(arguments) == 2:
        emit(probe(arguments[1]))
        return
    if arguments[:1] == ["jobs"]:
        emit({"jobs": journal.listing(arguments[1:])})
        return
    if arguments[:1] and arguments[0] in ("follow", "cancel", "ack"):
        action = {"follow": lambda folders, job: journal.follow(folders, job, emit),
                  "cancel": journal.cancel, "ack": journal.acknowledge}[arguments[0]]
        action(arguments[2:], arguments[1])
        return
    signal.signal(signal.SIGTERM, cancel)
    try:
        request = json.loads(sys.stdin.readline())
        if "job" in request:
            journal.launch(request["journal"], request, lambda record: work(request, record), emit)
            return
        result = run(request)
    except Cancelled:
        result = {"cancelled": True, "errors": []}
    emit({"result": result})


if __name__ == "__main__":
    main(sys.argv[1:])
