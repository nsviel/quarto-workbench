"""Private checkpoint shared by Agenda review and document extraction."""

from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import sys
from tempfile import NamedTemporaryFile
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "paths"))
import dotfiles_paths
from timetable_import import verify_review
from assistant_protocol import RequestError, emit
from document_common import document_identity

MAX_BYTES = 128 * 1024 * 1024


def checkpoint_path():
    return dotfiles_paths.state_dir() / "quickshell/timetable-task.json"


def binding(account):
    if not isinstance(account, str) or not account or len(account) > 1024:
        raise RequestError("The Agenda account is unavailable for Agenda recovery.")
    return hashlib.sha256(account.encode()).hexdigest()


def load(account):
    fingerprint = binding(account)
    try:
        fd = os.open(checkpoint_path(), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as stream:
        metadata = os.fstat(stream.fileno())
        if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                or metadata.st_mode & 0o077 or metadata.st_size > MAX_BYTES):
            raise RequestError("The Agenda task checkpoint is not a private local file.")
        payload = stream.read(MAX_BYTES + 1)
    if len(payload) > MAX_BYTES:
        raise RequestError("The Agenda task checkpoint exceeds the recovery capacity.")
    envelope = json.loads(payload)
    if envelope.get("version") in (1, 2) and envelope.get("account") == fingerprint:
        return envelope
    return None


def read(account):
    return (load(account) or {}).get("cache")


def sync_directory(path):
    directory = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def store(path, envelope):
    payload = json.dumps(envelope,
                         ensure_ascii=False, separators=(",", ":")).encode()
    if len(payload) > MAX_BYTES:
        raise RequestError("The Agenda task checkpoint exceeds the recovery capacity.")
    temporary = None
    try:
        with NamedTemporaryFile(dir=path.parent, prefix=".agenda-task-", delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        sync_directory(path.parent)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def reference(cache):
    if not cache.get("taskId"):
        return cache
    return {"timetableRef": cache["taskId"], "file": cache["file"]}


def resolve(account, payload):
    if "timetableRef" not in payload:
        return payload
    cache = read(account)
    if not cache or reference(cache) != payload:
        raise RequestError("The saved timetable is no longer active. Attach it again in a new conversation.")
    return cache


@contextmanager
def locked():
    path = checkpoint_path()
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    fd = os.open(path.with_suffix(".lock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "rb") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        yield path


def verify_document(cache):
    if cache.get("identity") is not None and document_identity(cache["file"]) != cache["identity"]:
        raise RequestError("The timetable has changed. Attach it again in a new conversation.")


def begin_write(entries, signature):
    if any(entry.get("saved") for entry in entries):
        raise RequestError("An Agenda change was already saved. Review the remaining changes.")
    pending = [entry.get("pendingWrite") for entry in entries]
    if any(value and value != signature for value in pending):
        raise RequestError("An interrupted request changed. Verify its outcome before replacing it.")
    return bool(pending[0])


def change(account, field, value, *, task_id=None, turn_id=None, revision=None, verify=False):
    with locked() as path:
        envelope = load(account) or {"account": binding(account)}
        task = envelope.get("task") or {}
        if task_id and (task_id != task.get("id") or (turn_id and turn_id != task.get("turnId"))):
            raise RequestError("This Agenda task was replaced. Review a new proposal.")
        if field == "task" and revision != envelope.get("revision"):
            raise RequestError("The Agenda task changed in another session. Reopen it before confirming.")
        if verify and not task.get("current"):
            raise RequestError("The previous Agenda proposal was superseded. Review a new proposal.")
        if verify and (task.get("review") or {}).get("timetable"):
            cache = envelope.get("cache") or {}
            if not cache or task["review"].get("documentRef") != reference(cache).get("timetableRef"):
                raise RequestError("The timetable task was replaced. Review a new proposal.")
            verify_document(cache)
            if (value.get("review") or {}).get("documentRef") != task["review"].get("documentRef"):
                raise RequestError("The reviewed timetable changed. Rebuild the proposal.")
            verify_review(cache, value.get("operations", []))
        if field == "task":
            envelope["revision"] = uuid4().hex
        envelope.update(version=2, **{field: value})
        store(path, envelope)
        return envelope.get("revision")


def update_context(context, action, payload, result):
    if not context:
        return
    events = context["events"]
    calendar = payload.get("calendarId")
    affected = {payload.get("eventId"), *result.get("occurrenceIds", [])}

    def keep(event):
        if event["calendarId"] != calendar:
            return True
        if action == "delete-calendar" or (action in ("delete", "move") and event["id"] in affected):
            return False
        if (payload.get("series") or payload.get("following")) and event.get("revision") == payload.get("expectedRevision"):
            return (action == "delete" and payload.get("following")
                    and event["id"].rsplit("_", 1)[-1] < payload["eventId"].rsplit("_", 1)[-1])
        return True

    if action != "create":
        events = [event for event in events if keep(event)]
    if result.get("event"):
        fields = ("id", "calendarId", "title", "start", "end", "allDay", "location", "color",
                  "recurring", "busy", "revision", "metadata")
        event = {key: result["event"][key] for key in fields if key in result["event"]}
        event.update(editable=True, accountSource=payload["expectedSource"])
        for index, previous in enumerate(events):
            if (previous["calendarId"], previous["id"]) == (event["calendarId"], event["id"]):
                events[index] = event
                break
        else:
            events.append(event)
        events = events[-16:]
    context["events"] = events


def run_batch(command, inspect, mutate, describe_error, progress=emit):
    if not isinstance(command.get("task"), dict) or not isinstance(command.get("entries"), list):
        raise RequestError("Invalid Agenda batch.")
    account, task, entries = (command[key] for key in ("account", "task", "entries"))
    selected = {i for i, row in enumerate(task["operations"]) if row.get("included") and not row.get("saved")}
    indices = [index for entry in entries for index in entry["indices"]]
    if (not indices or any(type(index) is not int for index in indices)
            or len(indices) != len(selected) or set(indices) != selected):
        raise RequestError("The batch no longer matches the reviewed changes.")
    operations = task["operations"]
    parents = {row["operationId"]: row for row in operations if row["operation"] == "create-calendar"}
    calendars, dependents = [], []
    preceding = set()
    for entry in entries:
        payload = entry["payload"]
        for index in entry["indices"]:
            row = operations[index]
            if entry["operation"] != row["operation"]:
                raise RequestError("The batch no longer matches the reviewed changes.")
            if (task.get("review") or {}).get("timetable") and (
                (row["operation"] == "create" and ("repeat" in payload or any(
                    payload.get(key) != row.get(key) for key in ("start", "end", "allDay", "calendarId", "operationId")
                ))) or (row["operation"] == "create-calendar" and payload.get("name") != row.get("title"))
            ):
                raise RequestError("The write no longer matches the filtered occurrences. Rebuild the proposal.")
        if entry["operation"] == "create-calendar":
            calendars.append(payload)
            preceding.add(payload.get("operationId"))
        if destination := payload.get("destinationCalendar"):
            parent_id = destination["operationId"]
            parent = parents.get(parent_id)
            if not parent or (not parent.get("saved") and parent_id not in preceding):
                return {"review": True, "error":
                        f"Include the creation of {destination['name']} before applying its dependent changes."}
            dependents.append({"operation": entry["operation"], "payload": payload, "calendarSaved": bool(parent.get("saved"))})
    batch = {"calendars": calendars, "dependents": dependents} if dependents else None
    try:
        inspection = inspect({"proposals": command["proposals"], "expectedSource": account, "batch": batch})
    except Exception as error:
        return {"error": describe_error(error)[1], "review": True}
    conflicts = {str(index): items for index, items in inspection["conflicts"].items()}
    if inspection["incomplete"] or (conflicts != command["conflicts"] and any(conflicts.values())):
        return {"review": True, "inspection": inspection}
    for index in indices:
        task["operations"][index]["acceptedConflicts"] = conflicts.get(str(index), [])
    revision = change(account, "task", task, revision=command.get("revision"), verify=True)

    for position, entry in enumerate(entries, 1):
        indices = entry["indices"]
        action = entry["operation"]
        payload = dict(entry["payload"], expectedSource=account)
        signature = json.dumps([action, payload], ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        with locked() as path:
            envelope = load(account) or {}
            if envelope.get("revision") != revision:
                raise RequestError("The Agenda task changed in another session. Reopen it before confirming.")
            task = envelope["task"]
            operations = task["operations"]
            pending = operations[indices[0]].get("pendingWrite")
            if pending and pending == entry.get("legacySignature"):
                signature = pending
            resumed = begin_write([operations[index] for index in indices], signature)
            patch = {"pendingWrite": signature}
            for index in indices:
                operations[index].update(patch)
            envelope["revision"] = revision = uuid4().hex
            store(path, envelope)
            progress(progress="started", revision=revision, indices=indices, patch=patch, position=position)
            if action in ("update", "delete"):
                payload["receiptId"] = operations[indices[0]]["operationId"]
                if resumed:
                    payload["resumeWrite"] = True
            try:
                result = mutate(action, payload)
            except Exception as error:
                return {"revision": revision, "failure": describe_error(error)[1],
                        "remaining": len(selected) - len(indices), "indices": indices}
            patch = {"saved": True, "pendingWrite": ""}
            for index in indices:
                operations[index].update(patch)
            update_context(task.get("context"), action, payload, result)
            envelope["revision"] = revision = uuid4().hex
            store(path, envelope)
        selected.difference_update(indices)
        progress(progress="saved", revision=revision, indices=indices, patch=patch, position=position,
                 action=action, result=result, context=task.get("context"))
    return {"revision": revision}


def write(account, cache, task_id=None, turn_id=None):
    change(account, "cache", cache, task_id=task_id, turn_id=turn_id)


def clear(account, revision):
    with locked() as path:
        envelope = load(account)
        if envelope is not None:
            if envelope.get("revision") != revision:
                raise RequestError("The Agenda task changed in another session. Reopen it before discarding it.")
            path.unlink()
            sync_directory(path.parent)


def respond(command):
    account = command["account"]
    operation = command["operation"]
    if operation == "load":
        envelope = load(account) or {}
        result = {"task": envelope.get("task"), "revision": envelope.get("revision")}
        cache = envelope.get("cache")
        if cache:
            try:
                verify_document(cache)
                result["document"] = reference(cache)
            except (RequestError, OSError):
                result["invalidDocument"] = True
        return result
    if operation == "save":
        revision = change(account, "task", command["task"], revision=command.get("revision"),
                          verify=command.get("verify") is True)
        return {"revision": revision}
    if operation == "clear":
        clear(account, command.get("revision"))
        return {}
    raise RequestError("Unknown Agenda task operation.")


def main(apply=None):
    while raw := sys.stdin.buffer.readline(MAX_BYTES + 1):
        if len(raw) > MAX_BYTES or not raw.endswith(b"\n"):
            emit(error="The Agenda task exceeds the recovery capacity.")
            return
        try:
            command = json.loads(raw)
            if not isinstance(command, dict):
                raise RequestError("Invalid Agenda task request.")
            emit(**(apply(command) if apply and command.get("operation") == "apply" else respond(command)))
        except RequestError as error:
            emit(error=str(error))
        except (OSError, ValueError, KeyError, TypeError):
            emit(error="Could not read or save the private Agenda task.")


if __name__ == "__main__":
    main()
