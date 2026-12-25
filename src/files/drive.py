"""Proton Drive side of files.py, through the official CLI and its own session.

A Drive file or folder is written `proton-drive:/my-files/<uid>#<d|f>:<name>`. The CLI is only
ever given the `rename` and `skip` conflict strategies, items go to the trash and nothing is
deleted permanently. Raw CLI diagnostics are never shown: they can hold paths and account ids.
"""
import ctypes
import errno
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import tempfile
import time
from urllib.parse import quote, unquote

import safety

_libc = ctypes.CDLL(None)

PREFIX = "proton-drive:"
CLIP_TYPE = "application/x-dotfiles-drive"  # Ignored by other applications.
ROOT = "/my-files"
_UID = r"(?:[a-zA-Z0-9=_-]{88,108}|[a-zA-Z0-9_-]{22})"
_PATH = re.compile(rf"/my-files(?:/{_UID}~{_UID})?")
TRANSFER_TIMEOUT = 30 * 60
reached = False     # Whether the operation under way has called the CLI.


def is_ref(text):
    return text.startswith(PREFIX)


def parse(ref):
    """(CLI path, is a folder, name) of a reference."""
    path, _, detail = ref[len(PREFIX):].partition("#")
    if not _PATH.fullmatch(path):
        raise OSError(errno.EINVAL, "Invalid Drive item")
    kind, _, name = detail.partition(":")
    return path, path == ROOT or kind == "d", unquote(name)


def make(path, directory, name):
    return f"{PREFIX}{path}#{'d' if directory else 'f'}:{quote(name, safe='')}"


def valid_name(name):
    if (not name or name in (".", "..") or name.startswith("-")
            or any(c in "/\\" or ord(c) < 32 or ord(c) == 127 for c in name)):
        raise OSError(errno.EINVAL, "Invalid name")
    return name


def local_argument(path):
    # The CLI expands glob patterns in local arguments.
    if any(character in path for character in "*?[{"):
        raise OSError(errno.EINVAL, "Proton Drive cannot use a local path with * ? [ or {")
    return path


def failure(code, diagnostic):
    if re.search(r"not logged in|log ?in first|no sessions?\b|not authenticated|session.*expired|\b401\b",
                 diagnostic, re.IGNORECASE):
        return "Sign-in required: open the Proton panel"
    return f"Proton Drive refused or could not finish the operation (code {code})"


def cli(request, *arguments, timeout=120, watch=None):
    """One CLI call. It is stopped with the helper, on cancellation or timeout."""
    global reached
    reached = True
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as diagnostics:
        try:
            process = subprocess.Popen([request["cli"], "filesystem", *arguments, "--json"],
                                       stdin=subprocess.DEVNULL, stdout=output, stderr=diagnostics,
                                       start_new_session=True, preexec_fn=_die_with_parent)
        except OSError:
            raise OSError(errno.ENOENT, "Proton Drive CLI unavailable") from None
        deadline = time.monotonic() + timeout
        try:
            while True:
                try:
                    code = process.wait(0.5)
                    break
                except subprocess.TimeoutExpired:
                    if watch:
                        watch()
                    if time.monotonic() > deadline:
                        raise OSError(errno.ETIMEDOUT, "Proton Drive request timed out") from None
        finally:
            if process.poll() is None:
                stop(process)
        if code:
            diagnostics.seek(0)
            raise OSError(errno.EIO, failure(code, diagnostics.read(4000).decode(errors="replace")))
        output.seek(0)
        try:
            result = json.loads(output.read() or "null")
        except ValueError:
            raise OSError(errno.EIO, "Unreadable answer from Proton Drive") from None
    # A listing may carry a damaged node as `ok: false`; only a change reports failures that way.
    if arguments[0] != "list" and refused(result):
        raise OSError(errno.EIO, "Proton Drive reported a failure; check the folder before retrying")
    return result


def _die_with_parent():
    """The CLI has a session of its own: should the helper be killed, it must not go on alone."""
    _libc.prctl(1, signal.SIGTERM)      # PR_SET_PDEATHSIG


def stop(process):
    for sent in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sent)
            process.wait(5)
            return
        except ProcessLookupError:
            return
        except subprocess.TimeoutExpired:
            continue


def refused(value):
    if isinstance(value, list):
        return any(refused(item) for item in value)
    if not isinstance(value, dict):
        return False
    return bool(value.get("failedItems")) or value.get("ok") is False and "error" in value


def listing(request, path):
    """{name: node path} of a folder, read now."""
    nodes = cli(request, "list", path)
    if not isinstance(nodes, list):
        raise OSError(errno.EIO, "Unreadable answer from Proton Drive")
    found = {}
    for node in nodes:
        name = node.get("name") or {}
        if name.get("ok") is True and isinstance(node.get("uid"), str):
            found[name.get("value")] = f"{ROOT}/{node['uid']}"
    return found


def refuse_links(path):
    """Drive has no symbolic links, and following one could send a file kept elsewhere."""
    mode = os.lstat(path).st_mode
    if stat.S_ISDIR(mode):
        with os.scandir(path) as entries:
            for entry in entries:
                refuse_links(entry.path)
    elif not stat.S_ISREG(mode):
        raise OSError(errno.EINVAL, "Links and special files cannot be sent to Proton Drive")


def size_of(path):
    total = 0
    for root, _, names in os.walk(path):
        for name in names:
            try:
                total += os.lstat(os.path.join(root, name)).st_size
            except OSError:
                pass
    return total


def download(request, path, staging, progress):
    """Fetch one node into an empty private directory. Returns (local item, skipped count)."""
    local_argument(staging)
    seen = [0]

    def watch():
        size = size_of(staging)
        progress.add(max(0, size - seen[0]))
        seen[0] = size

    result = cli(request, "download", path, staging, "--file-conflict-strategy", "rename",
                 "--folder-conflict-strategy", "rename", timeout=TRANSFER_TIMEOUT, watch=watch)
    result = result if isinstance(result, dict) else {}
    skipped = result.get("skippedItems") or 0
    names = os.listdir(staging)
    if len(names) != 1 or not result.get("transferredItems"):
        raise OSError(errno.EIO, "Nothing was downloaded (Proton Docs and Sheets are skipped)"
                      if skipped else "Could not verify the download")
    return os.path.join(staging, names[0]), skipped


def scratch(request, files):
    """A private folder for a second copy, only used to verify a move."""
    root = request.get("cache") or os.path.expanduser("~/.cache/dotfiles/files")
    os.makedirs(root, mode=0o700, exist_ok=True)
    path = tempfile.mkdtemp(prefix="verify-", dir=local_argument(root))
    if files.JOB:
        files.JOB.scratch(path)
    return path


def downloaded_twice(request, files, path, item, progress):
    """Whether a second, independent download gives what `item` holds. It catches a change made
    on Drive since the first one, and a transfer that did not deliver the same bytes."""
    directory = scratch(request, files)
    try:
        other, skipped = download(request, path, directory, progress)
        return not skipped and safety.contents(other) == safety.contents(item)
    finally:
        files.remove_tree(directory)


def upload_verified(request, files, source, folder, before, progress):
    """Fetch what was just sent and compare it, then check the source did not change."""
    new = [node for node in listing(request, folder).values() if node not in before]
    if len(new) != 1:
        raise safety.Uncertain("what was sent cannot be identified on Drive")
    directory = scratch(request, files)
    try:
        item, skipped = download(request, new[0], directory, progress)
        state = safety.record(source)
        if skipped or safety.contents(item) != safety.contents(source):
            raise safety.Uncertain("what is on Drive differs from the original")
        if safety.record(source) != state:
            raise safety.Uncertain("the original was modified during the check")
    finally:
        files.remove_tree(directory)


def transfer(request, files):
    """Copy or move when the source or the destination is on Drive. See files.transfer."""
    move = request["op"] == "move"
    target, policy = request["target"], request.get("policy", "ask")
    upload = is_ref(target)
    if upload:
        folder = parse(target)[0]
        present = listing(request, folder)
    else:
        folder = local_argument(target)
        if not os.path.isdir(folder):
            return {"errors": ["The destination is not a folder"]}
        present = None

    def exists(name):
        return name in present if upload else os.path.lexists(os.path.join(folder, name))

    items = []
    for source in request["sources"]:
        if is_ref(source):
            path, directory, name = parse(source)
            here = upload and path in present.values()
        else:
            path = os.path.normpath(source)
            directory, name = os.path.isdir(path) and not os.path.islink(path), os.path.basename(path)
            here = False
        if not (move and here):
            items.append((source, path, directory, name, here))
    if policy == "ask":
        if found := files.conflicts([(name, here) for _, _, _, name, here in items], exists):
            return {"conflicts": found, "request": request}

    done, skipped, errors = 0, 0, []
    progress = files.Progress()
    for number, (source, path, directory, name, here) in enumerate(items, 1):
        progress.name = f"{name} ({number}/{len(items)})" if len(items) > 1 else name
        files.emit({"progress": {"name": progress.name, "bytes": 0}})
        progress.bytes = 0
        progress.published = False
        try:
            taken = exists(name)
            if files.left_out(policy, here, taken):
                skipped += 1
                continue
            remote = is_ref(source)
            if remote and upload:
                inside(request, path, folder, present, move, directory, name,
                       next(candidate for candidate in files.candidates(name, directory)
                            if candidate not in present) if here or taken else name)
            elif remote:
                staging = files.staging_folder(folder, "")
                try:
                    item, left = download(request, path, staging, progress)
                    if move:
                        safety.sync_tree(item)
                    final = place(files, item, folder, directory)
                    progress.published = True
                finally:
                    files.remove_tree(staging)
                if left:
                    errors.append(f"{name}: {left} item(s) not downloaded (Proton Docs or Sheets)")
                elif move:
                    try:
                        safety.sync_directory(folder)
                        if not downloaded_twice(request, files, path, final, progress):
                            raise safety.Uncertain("it changed on Drive or did not arrive identical")
                        cli(request, "trash", path)
                    except OSError as error:
                        errors.append(f"{name}: downloaded, but the Drive original remains ({files.reason(error)})")
            else:
                if not name:
                    raise OSError(errno.EINVAL, "This folder cannot be sent")
                local_argument(path)
                refuse_links(path)
                before = set(listing(request, folder).values()) if move else set()
                manifest = safety.record(path) if move else None
                result = cli(request, "upload", path, folder,
                             "--file-conflict-strategy", "skip" if policy == "skip" else "rename",
                             "--folder-conflict-strategy", "skip" if policy == "skip" else "rename",
                             timeout=TRANSFER_TIMEOUT)
                result = result if isinstance(result, dict) else {}
                sent, left = result.get("transferredItems") or 0, result.get("skippedItems") or 0
                if left:
                    errors.append(f"{name}: {left} item(s) not sent, already on Drive")
                elif not sent and not directory:
                    raise OSError(errno.EIO, "Could not verify the upload")
                elif move:
                    progress.published = bool(sent)
                    if not sent:
                        errors.append(f"{name}: upload not verified, the original remains")
                    else:
                        try:
                            upload_verified(request, files, path, folder, before, progress)
                            if safety.record(path) != manifest:
                                raise safety.Uncertain("the original was modified during the transfer")
                            if message := files.command(["gio", "trash", "--", path]):
                                raise safety.Uncertain(message)
                        except OSError as error:
                            errors.append(f"{name}: sent, but the original remains ({files.reason(error)})")
                if present is not None:
                    present.setdefault(name, "")
            done += 1
            if files.JOB:
                files.JOB.done(name)
        except files.Cancelled:
            if move and progress.published:
                errors.append(f"{name}: transferred, but the original remains (cancelled)")
            return {"cancelled": True, "done": done, "errors": errors}
        except OSError as error:
            errors.append(f"{name}: {files.reason(error)}")
    result = files.conclude(request, done, skipped, errors)
    if request.get("notify") and done and shutil.which("notify-send"):
        files.command(["notify-send", "-a", "Proton Drive", "Proton Drive", f"Downloaded {done} item(s)"])
    return result


def inside(request, path, folder, present, move, directory, name, final):
    """Copy or move between two Drive folders. The server refuses duplicate names."""
    if directory and path == folder:
        raise OSError(errno.EINVAL, "Cannot copy a folder into itself")
    if final != name:
        valid_name(final)
    if not move:
        cli(request, "copy", path, folder, *([] if final == name else ["--name", final]))
    elif final == name:
        cli(request, "move", path, folder)
    else:
        # `move` takes no name: rename first, and restore the name if the move fails.
        cli(request, "rename", path, final)
        try:
            cli(request, "move", path, folder)
        except BaseException:
            cli(request, "rename", path, name)
            raise
    present[final] = path


def place(files, item, folder, directory):
    """Give a downloaded item the first free name, without replacing anything."""
    for name in files.candidates(os.path.basename(item), directory):
        try:
            files.rename_noreplace(item, os.path.join(folder, name))
            return os.path.join(folder, name)
        except FileExistsError:
            continue


OPEN_LIMIT = 5
OPEN_KEPT = 24 * 3600


def purge(root):
    """Remove the temporary copies of earlier days that are still exactly what was downloaded:
    read-only, unmodified since, alone in their folder and open nowhere."""
    for folder in os.scandir(root):
        try:
            marker = folder.path + ".downloaded"
            with open(marker) as reader:
                name, size, modified = json.load(reader)
            item = os.path.join(folder.path, name)
            info = os.lstat(item)
            if (time.time() - os.lstat(marker).st_mtime < OPEN_KEPT or os.listdir(folder.path) != [name]
                    or (info.st_size, info.st_mtime_ns) != (size, modified)
                    or stat.S_IMODE(info.st_mode) != 0o400):
                continue
            with safety.unused(item):
                os.unlink(item)
            os.rmdir(folder.path)
            os.unlink(marker)
        except (OSError, ValueError):
            continue        # Not ours to judge: kept.


def open_temporary(request, files):
    """Download a private, read-only copy and open it. Changes are not sent back."""
    base = os.environ.get("XDG_RUNTIME_DIR")
    root = os.path.join(base, "dotfiles", "drive-open") if base else os.path.expanduser("~/.cache/dotfiles/drive-open")
    os.makedirs(root, mode=0o700, exist_ok=True)
    purge(root)
    errors, progress = [], files.Progress()
    for source in request["sources"][:OPEN_LIMIT]:
        path, _, name = parse(source)
        progress.name = name
        files.emit({"progress": {"name": name, "bytes": 0}})
        directory = tempfile.mkdtemp(dir=root)
        try:
            item, _ = download(request, path, directory, progress)
            os.chmod(item, 0o400)
            info = os.lstat(item)
            with open(directory + ".downloaded", "w") as writer:
                json.dump([os.path.basename(item), info.st_size, info.st_mtime_ns], writer)
            errors += files.open_files([item])["errors"]
        except BaseException as error:
            files.remove_tree(directory)
            if not isinstance(error, OSError):
                raise
            errors.append(f"{name}: {files.reason(error)}")
    notice = "" if errors else "Opened a temporary read-only copy: changes are not sent to Proton Drive"
    return {"errors": errors + files.not_opened(request["sources"], OPEN_LIMIT), "notice": notice}


def operate(request, files):
    """New folder, rename, trash and temporary opening on Drive."""
    op = request["op"]
    if op == "open":
        return open_temporary(request, files)
    if op == "trash":
        paths = [parse(source)[0] for source in request["sources"]]
        if ROOT in paths:
            raise OSError(errno.EINVAL, "My files cannot be moved to the trash")
        for start in range(0, len(paths), 50):
            cli(request, "trash", *paths[start:start + 50])
        return {"errors": []}
    name = valid_name(request["name"])
    if op == "rename" and parse(request["sources"][0])[2] == name:
        return {"errors": []}
    folder = parse(request["target"])[0]
    if name in listing(request, folder):
        raise FileExistsError(errno.EEXIST, "Already exists")
    if op == "mkdir":
        cli(request, "create-folder", folder, name)
    else:
        cli(request, "rename", parse(request["sources"][0])[0], name)
    return {"errors": []}
