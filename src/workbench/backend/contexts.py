"""The compilation context and the one explicitly supported external resource root."""

from contextlib import ExitStack
import hashlib
import os
from pathlib import Path
import stat
import tempfile

import project


def extensions(root):
    logical = root / "_extensions"
    try:
        physical = logical.resolve(strict=True)
        if (physical.is_dir() and ".git" not in physical.parts and not root.resolve().is_relative_to(physical)
                and os.access(physical, os.R_OK | os.X_OK)):
            return physical
    except (OSError, RuntimeError):
        pass
    return None


def git_boundary(folder):
    # A .git file also marks linked worktrees and submodules. Retain the
    # worktree path as the identity of its working files.
    for parent in (folder, *folder.parents):
        marker = parent / ".git"
        try:
            if marker.is_dir() and (marker / "HEAD").is_file():
                return str(parent)
            if marker.is_file():
                with marker.open("rb") as stream:
                    line = stream.readline(4096).strip()
                pointer = line.removeprefix(b"gitdir: ")
                if pointer != line and pointer and (parent / os.fsdecode(pointer) / "HEAD").is_file():
                    return str(parent)
        except (OSError, ValueError):
            continue
    return ""


def describe(root):
    physical = root.resolve()
    extension = extensions(root)
    return {
        "project": execution("project", root, physical),
        "extensions": execution("extensions", root / "_extensions", extension) if extension else None,
    }


def execution(mode, logical, physical):
    return {"mode": mode, "logical": str(logical), "directory": str(physical),
            "identity": f"{mode}:{physical}", "gitRoot": git_boundary(physical),
            "permission": "review"}


def ignored(name):
    return (name in project.RENDER_EXCLUDED or name in {".cache", ".DS_Store", ".pytest_cache", "_freeze"}
            or name.startswith((".qwb-", ".#", "#")) or name.endswith((".tmp", ".swp", "~")))


def fingerprint(files):
    digest = hashlib.sha256()
    for relative, path in sorted(files.items()):
        try:
            status = path.stat()
        except OSError:
            continue
        if stat.S_ISREG(status.st_mode):
            digest.update(os.fsencode(relative))
            digest.update(f":{status.st_ino}:{status.st_size}:{status.st_mtime_ns}:{status.st_ctime_ns}\n".encode())
    return digest.hexdigest()


SOURCE_SUFFIXES = {".lua", ".py", ".r", ".qmd", ".md", ".txt", ".yml", ".yaml", ".json",
                   ".css", ".scss", ".sass", ".js", ".mjs", ".ts", ".html", ".hbs", ".tex",
                   ".typ", ".ejs", ".j2", ".xml", ".svg"}
SOURCE_LIMIT = 40_000


def source_path(directory, name):
    relative = Path(name)
    if (relative.is_absolute() or not relative.parts or relative.suffix.lower() not in SOURCE_SUFFIXES
            or any(part in (".", "..") or part.startswith(".") or ignored(part)
                   or Path(part).stem.casefold() in {"credentials", "secrets", "auth", "tokens"} for part in relative.parts)):
        raise ValueError("Choose a supported extension source file.")
    return directory / relative


def source_snapshot(directory, name, apply=None, recovery=None):
    """Pin the source directory without following internal links, and bound what can be disclosed."""
    path = source_path(directory, name)
    folder = project.recovery_directory(path.parent)
    try:
        pinned = Path(f"/proc/self/fd/{folder}") / path.name
        boundary = git_boundary(path.parent)
        descriptor = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
        with os.fdopen(descriptor, "rb") as stream:
            status = os.fstat(stream.fileno())
            if not stat.S_ISREG(status.st_mode) or status.st_size > SOURCE_LIMIT:
                raise ValueError("Choose a regular UTF-8 source file of at most 40 KB.")
            data = stream.read(SOURCE_LIMIT + 1)
        if len(data) > SOURCE_LIMIT or b"\0" in data:
            raise ValueError("Choose a UTF-8 source file of at most 40 KB.")
        text = data.decode("utf-8")
        identity = project.file_identity(status)
        serialized = [str(part) for part in identity]
        if apply is not None:
            base, replacement, expected_identity, expected_boundary = apply
            visible_parent, pinned_parent = os.stat(path.parent), os.fstat(folder)
            if (boundary != expected_boundary or serialized != expected_identity or text != base
                    or (visible_parent.st_dev, visible_parent.st_ino) != (pinned_parent.st_dev, pinned_parent.st_ino)):
                raise ValueError("The extension file or its Git boundary changed. Request a fresh review.")
            if len(replacement.encode("utf-8")) > SOURCE_LIMIT or "\0" in replacement:
                raise ValueError("The proposed replacement exceeds the source limit.")
            if "\r\n" in base and "\n" not in base.replace("\r\n", ""):
                replacement = replacement.replace("\r\n", "\n").replace("\n", "\r\n")
            if base.startswith("\ufeff") and not replacement.startswith("\ufeff"):
                replacement = "\ufeff" + replacement
            if recovery is not None:
                project.recover(recovery, path, base)
            try:
                project.write(pinned, replacement, expected=base, owner=identity)
            except project.RecoveryRequired as error:
                raise project.RecoveryRequired(
                    f"Concurrent changes at {path}. Inspect .qwb-write-*.tmp in {path.parent}."
                ) from error
        return {"source": text, "fileIdentity": serialized, "gitRoot": boundary}
    finally:
        os.close(folder)


def apply_extension_plan(directory, plan, recovery):
    """Review publication uses the existing transaction with link-free, pinned parents."""
    if not isinstance(plan, list) or not 1 <= len(plan) <= 12:
        raise ValueError("Invalid extension review plan.")
    targets, changes, creates, owners = set(), {}, {}, {}
    with ExitStack() as stack:
        staging = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="qwb-extension-review-")))
        for index, entry in enumerate(plan):
            path = source_path(directory, entry["path"])
            text, before = entry["text"], entry["base"]
            if path in targets or not isinstance(text, str) or len(text.encode()) > SOURCE_LIMIT or "\0" in text:
                raise ValueError("Invalid or repeated extension source in the review.")
            targets.add(path)
            if (path.parent.resolve() != path.parent or git_boundary(path.parent) != entry["gitRoot"]
                    or entry["gitRoot"] != git_boundary(directory)):
                raise ValueError("The extension Git or directory boundary changed.")
            descriptor = project.recovery_directory(path.parent)
            stack.callback(os.close, descriptor)
            target = Path(f"/proc/self/fd/{descriptor}") / path.name
            if before is None:
                if target.exists() or target.is_symlink():
                    raise ValueError(f"{path.name} appeared since the proposal.")
                source = staging / str(index)
                source.write_text(text, encoding="utf-8")
                creates[target] = source
            else:
                status = target.lstat()
                identity = project.file_identity(status)
                if (not stat.S_ISREG(status.st_mode) or [str(part) for part in identity] != entry["fileIdentity"]
                        or project.read(target) != before):
                    raise ValueError(f"{path.name} changed since the proposal.")
                if "\r\n" in before and "\n" not in before.replace("\r\n", ""):
                    text = text.replace("\r\n", "\n").replace("\n", "\r\n")
                if before.startswith("\ufeff") and not text.startswith("\ufeff"):
                    text = "\ufeff" + text
                changes[target], owners[target] = (before, text), identity
        project.commit(changes, creates, course=directory, recovery=recovery, owners=owners)
