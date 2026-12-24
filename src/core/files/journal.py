"""Long operations of files.py live outside the interface.

The process the shell starts only records the operation, forks a worker in its own session and
follows it. Reloading or restarting the shell ends the follower, never the worker; the next
shell finds the record and follows again. A worker stopped by anything but Cancel (logout), or
gone without a result (power loss, crash), was interrupted: it is reported until dismissed, and
its temporary copies are removed only when nothing can be lost by it.

    <folder>/<id>.json      the operation, its progress, then its result
    <folder>/<id>.lock      held by the worker while it lives
    <folder>/<id>.cancel    Cancel was asked for
    <folder>/running.lock   one long operation at a time
"""
import fcntl
import json
import os
import re
import signal
import time

import safety

_ID = re.compile(r"[a-z0-9-]{1,64}")


def _lock(path):
    """The descriptor of an exclusive lock, or None if another process holds it."""
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(descriptor)
        return None
    return descriptor


def _alive(path):
    descriptor = _lock(path)
    if descriptor is None:
        return True
    os.close(descriptor)
    return False


class Record:
    def __init__(self, folder, identifier):
        if not _ID.fullmatch(identifier):
            raise ValueError("Invalid operation")
        self.path = os.path.join(folder, identifier + ".json")
        self.lock = os.path.join(folder, identifier + ".lock")
        self.cancel = os.path.join(folder, identifier + ".cancel")
        self.data = {"id": identifier}

    def load(self):
        try:
            with open(self.path, "rb") as reader:
                self.data = json.load(reader)
            return True
        except (OSError, ValueError):
            return False

    def save(self, durable=True):
        """Replaced atomically. `durable` changes must survive a power loss."""
        temporary = self.path + ".new"
        with open(temporary, "w", opener=lambda path, flags: os.open(path, flags, 0o600)) as writer:
            json.dump(self.data, writer)
            if durable:
                writer.flush()
                os.fsync(writer.fileno())
        os.replace(temporary, self.path)
        if durable:
            safety.sync_directory(os.path.dirname(self.path))

    def delete(self):
        for path in (self.path, self.path + ".new", self.lock, self.cancel):
            try:
                os.unlink(path)
            except FileNotFoundError:
                pass

    # Written by the worker.
    def progress(self, value):
        self.data["progress"] = value
        try:
            self.save(durable=False)
        except OSError:
            pass        # Only the display suffers.

    def staging(self, path, source):
        """Before a temporary copy is created. `source` is "" when it cannot be compared."""
        self.data.setdefault("staging", []).append([path, source])
        self.save()

    def scratch(self, path):
        """A temporary of which another complete copy always exists."""
        self.data.setdefault("scratch", []).append(path)
        self.save()

    def removal(self, source, aside):
        """Before a verified source leaves its name."""
        self.data["removal"] = [source, aside]
        self.save()

    def done(self, name):
        self.data.setdefault("done", []).append(name)
        try:
            self.save(durable=False)
        except OSError:
            pass


def _create(folders, request):
    """Record and lock a new operation in the first folder that can hold it: the persistent
    one, else the runtime one, so that a full disk can still be emptied."""
    problem = None
    for folder in folders:
        try:
            os.makedirs(folder, mode=0o700, exist_ok=True)
            entry = Record(folder, request["job"])
            worker = _lock(entry.lock)
            if worker is None or os.path.exists(entry.path):
                raise OSError("This operation already exists")
            entry.data.update(label=request.get("label", ""), op=request["op"],
                              target=request.get("target", ""), sources=request.get("sources", []))
            entry.save()
            return entry, worker
        except OSError as error:
            problem = error
    raise OSError(problem.errno, f"Cannot record the operation: {problem.strerror or problem}")


def launch(folders, request, work, emit):
    """Run `work(record)` detached and follow it. Nothing starts without a record."""
    exclusive = None
    try:
        # One lock whatever folder holds the record: the last one, in the runtime directory.
        os.makedirs(folders[-1], mode=0o700, exist_ok=True)
        exclusive = _lock(os.path.join(folders[-1], "running.lock"))
        if exclusive is None:
            emit({"result": {"errors": ["Another file operation is in progress"]}})
            return
        entry, worker = _create(folders, request)
    except OSError as error:
        if exclusive is not None:
            os.close(exclusive)
        emit({"result": {"errors": [error.strerror or str(error)]}})
        return
    if os.fork() == 0:
        try:
            os.setsid()
            null = os.open(os.devnull, os.O_RDWR)
            for descriptor in (0, 1, 2):
                os.dup2(null, descriptor)
            entry.data["pid"] = os.getpid()
            entry.save(durable=False)
            result = work(entry)
            if result.get("cancelled") and not os.path.exists(entry.cancel):
                result = {"errors": _interruption(entry.data) + result.get("errors", []),
                          "interrupted": True}
            entry.data["result"] = result
            entry.save()
        finally:
            os._exit(0)     # Without a result, the record reads as interrupted.
    os.close(worker)
    os.close(exclusive)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    follow(folders, request["job"], emit)


def _find(folders, identifier):
    for folder in folders:
        entry = Record(folder, identifier)
        if os.path.exists(entry.path):
            return entry
    return None


def follow(folders, identifier, emit, delay=0.05):
    """Progress lines while the worker lives, then its result."""
    entry = _find(folders, identifier)
    shown = None
    while entry:
        alive = _alive(entry.lock)      # Before reading: a dead worker has written its last.
        if not entry.load():
            break
        if "result" in entry.data:
            emit({"result": entry.data["result"]})
            return
        progress = entry.data.get("progress")
        if progress and progress != shown:
            emit({"progress": progress})
            shown = progress
        if not alive:
            emit({"result": recover(entry)})
            return
        time.sleep(delay)
    emit({"result": {"errors": ["The record of this operation is lost: check the destination"]}})


def _interruption(data):
    names = ", ".join(os.path.basename(source.rstrip("/").rpartition("#")[2])
                      for source in data.get("sources", [])[:3])
    errors = [f"Interrupted: {data.get('label', '').rstrip('…') or data.get('op', 'operation')}"
              + (f" ({names})" if names else "") + ". Check the destination before retrying"]
    if data.get("done"):
        errors.append(f"finished before the interruption: {len(data['done'])} item(s)")
    return errors


def recover(entry):
    """Explain an interrupted operation and tidy what is safe to tidy. Returns its result."""
    worker = _lock(entry.lock)
    if worker is None:
        return {"errors": []}
    try:
        if not entry.load():
            return {"errors": []}
        if "result" in entry.data:
            return entry.data["result"]
        data = entry.data
        errors = _interruption(data)
        removal = data.get("removal")
        if removal and os.path.lexists(removal[1]):
            try:
                safety.rename_noreplace(removal[1], removal[0])
                errors.append(f"the copy is complete; some originals remain in {removal[0]}")
            except OSError:
                errors.append(f"the copy is complete; some originals remain in {removal[1]}")
        for path in data.get("scratch", []):
            try:
                safety.remove_tree(path)
            except OSError:
                pass
        for staging, source in data.get("staging", []):
            if not os.path.lexists(staging):
                continue
            item = os.path.join(staging, "item")
            try:
                if not os.listdir(staging) or source and safety.redundant(item, source):
                    safety.remove_tree(staging)
                    continue
            except OSError:
                pass
            errors.append(f"partial copy kept in {staging}")
        result = {"errors": errors, "interrupted": True}
        data["result"] = result
        try:
            entry.save()
        except OSError:
            pass
        return result
    finally:
        os.close(worker)


def listing(folders):
    """Operations nobody has acknowledged yet, oldest first."""
    found = []
    for folder in folders:
        try:
            names = os.listdir(folder)
        except OSError:
            continue
        for name in names:
            identifier, _, suffix = name.partition(".")
            if suffix != "json" or not _ID.fullmatch(identifier):
                continue
            entry = Record(folder, identifier)
            if not entry.load():
                continue
            running = "result" not in entry.data and _alive(entry.lock)
            found.append((os.stat(entry.path).st_mtime, {"id": identifier, "running": running,
                                                         "label": entry.data.get("label", "")}))
    return [job for _, job in sorted(found, key=lambda pair: pair[0])]


def cancel(folders, identifier):
    entry = _find(folders, identifier)
    for _ in range(100):
        if not entry or not entry.load() or "result" in entry.data or not _alive(entry.lock):
            return
        if "pid" in entry.data:     # The lock is held: the number is still the worker's.
            try:
                os.close(os.open(entry.cancel, os.O_WRONLY | os.O_CREAT, 0o600))
            except OSError:
                pass        # It will read as an interruption, which hides nothing.
            os.kill(entry.data["pid"], signal.SIGTERM)
            return
        time.sleep(0.02)


def acknowledge(folders, identifier):
    entry = _find(folders, identifier)
    if entry and not _alive(entry.lock):
        entry.delete()
