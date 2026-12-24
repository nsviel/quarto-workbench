#!/usr/bin/env python3
"""Stand-in for the Proton Drive CLI: the "remote" is a local folder, node ids are inodes.

FAKE_REMOTE holds the tree, FAKE_LOG receives every command, and the FAKE_FAULT file, when
present, names the failure to reproduce. Like the real service it refuses duplicate names.
"""
import json
import os
from pathlib import Path
import shutil
import sys
import time

REMOTE = Path(os.environ["FAKE_REMOTE"])
TRASH = REMOTE.parent / "drive-trash"


def uid(path):
    return "v{0:021d}~n{0:021d}".format(path.stat().st_ino)


def node(path):
    if path == "/my-files":
        return REMOTE
    wanted = path.removeprefix("/my-files/")
    for found in REMOTE.rglob("*"):
        if uid(found) == wanted:
            return found
    sys.exit("Node not found")


def free(directory, name):
    candidate, number = directory / name, 0
    while candidate.exists():
        number += 1
        candidate = directory / f"{Path(name).stem} ({number}){Path(name).suffix}"
    return candidate


def refuse(target):
    if target.exists():
        sys.exit("A node with that name already exists")


def put(source, target):
    shutil.copytree(source, target) if source.is_dir() else shutil.copyfile(source, target)


def main(arguments):
    with open(os.environ["FAKE_LOG"], "a") as log:
        log.write(json.dumps(arguments) + "\n")
    fault_file = Path(os.environ["FAKE_FAULT"])
    fault = fault_file.read_text().strip() if fault_file.exists() else ""
    if fault == "signed-out":
        sys.exit("You are not logged in, please sign in")
    if arguments[0] != "filesystem" or arguments[-1] != "--json":
        sys.exit("Unexpected call")
    command, values, options = arguments[1], [], {}
    rest = iter(arguments[2:-1])
    for argument in rest:
        if argument.startswith("--"):
            options[argument] = next(rest)
        else:
            values.append(argument)
    if fault == "offline" or fault == f"fail-{command}":
        sys.exit("Network is unreachable for /secret/path account@example.invalid")
    result = {}
    if command == "list":
        result = [{"uid": uid(child), "name": {"ok": True, "value": child.name},
                   "type": "folder" if child.is_dir() else "file",
                   "totalStorageSize": child.stat().st_size,
                   "modificationTime": "2026-01-02T03:04:05Z"} for child in node(values[0]).iterdir()]
    elif command == "create-folder":
        target = node(values[0]) / values[1]
        refuse(target)
        target.mkdir()
    elif command == "rename":
        source = node(values[0])
        refuse(source.parent / values[1])
        source.rename(source.parent / values[1])
    elif command in ("move", "copy"):
        source = node(values[0])
        target = node(values[1]) / options.get("--name", source.name)
        refuse(target)
        source.rename(target) if command == "move" else put(source, target)
    elif command == "trash":
        TRASH.mkdir(exist_ok=True)
        for value in values:
            source = node(value)
            source.rename(free(TRASH, source.name))
    elif command == "upload":
        source, directory = Path(values[0]), node(values[1])
        strategy = options["--file-conflict-strategy"]
        if (directory / source.name).exists() and strategy == "skip":
            result = {"transferredItems": 0, "skippedItems": 1, "failedItems": 0}
        elif strategy in ("rename", "skip"):
            sent = free(directory, source.name)
            put(source, sent)
            if fault == "corrupt-upload":   # Reported as sent, but not what was given.
                (sent / next(os.walk(sent))[2][0] if sent.is_dir() else sent).write_text("corrupted")
            if fault == "touch-source-upload":
                source.write_text("written while being sent")
            result = {"transferredItems": 1, "skippedItems": 0, "failedItems": 0}
        else:
            sys.exit("Destructive strategy")
    elif command == "download":
        source, directory = node(values[0]), Path(values[1])
        if options["--file-conflict-strategy"] != "rename":
            sys.exit("Destructive strategy")
        if fault == "hang-download":
            (directory / source.name).write_text("part")
            time.sleep(60)
        put(source, free(directory, source.name))
        if fault == "change-after-download":    # Someone else edits the file on Drive.
            source.write_text("edited on Drive meanwhile")
        failed = 1 if fault == "partial-download" else 0
        result = {"transferredItems": 1, "skippedItems": 0, "failedItems": failed}
    else:
        sys.exit("Refused command: " + command)
    print(json.dumps(result))


main(sys.argv[1:])
