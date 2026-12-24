"""What every transfer relies on, whatever the provider: nothing is replaced, a source is only
removed once its copy is proven, and what cannot be proven is kept and reported.

`files.py` and `drive.py` call these; no interface implements its own version.
"""
import contextlib
import ctypes
import errno
import fcntl
import hashlib
import os
import secrets
import signal
import stat

CHUNK = 4 * 1024 * 1024
PARTIAL = ".dotfiles-partial-"      # A copy being built.
MOVING = ".dotfiles-moving-"        # A moved source while it is checked and removed.
_libc = ctypes.CDLL(None, use_errno=True)
# Errors after which a source can no longer be trusted to be readable again.
_SOURCE_LOST = (errno.EIO, errno.ENODEV, errno.ENXIO, errno.ESTALE, errno.ENOTCONN)


class Uncertain(OSError):
    """The source is kept: something does not prove that removing it loses nothing."""

    def __init__(self, message):
        super().__init__(errno.EBUSY, message)


def rename_noreplace(source, target):
    source_bytes, target_bytes = os.fsencode(source), os.fsencode(target)
    if _libc.renameat2(-100, source_bytes, -100, target_bytes, 1) == 0:  # RENAME_NOREPLACE
        return
    code = ctypes.get_errno()
    if code not in (errno.ENOSYS, errno.EINVAL, errno.EOPNOTSUPP):
        raise OSError(code, os.strerror(code), target)
    # Filesystems without RENAME_NOREPLACE: check, then rename.
    if os.path.lexists(target):
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), target)
    os.rename(source, target)


def remove_tree(path):
    """Delete a temporary copy, including read-only directories already given their mode."""
    if os.path.islink(path) or not os.path.isdir(path):
        os.unlink(path)
        return
    os.chmod(path, 0o700)
    with os.scandir(path) as entries:
        for entry in entries:
            remove_tree(entry.path)
    os.rmdir(path)


def source_lost(source, error):
    """A partial copy of this source may then be all that is left of it."""
    return not os.path.lexists(source) or getattr(error, "errno", None) in _SOURCE_LOST


def state_of(info, content=""):
    """What identifies an entry: `content` is a link's target or a copied file's digest."""
    return (stat.S_IFMT(info.st_mode), info.st_dev, info.st_ino, info.st_size,
            info.st_mtime_ns, info.st_ctime_ns, content)


def same(recorded, info, link="", moved=False):
    """Whether an entry is still the recorded one. A directory is compared by identity, its
    content being checked name by name. `moved` allows the new ctime that renaming the entry, or
    removing another hard link to it, gives."""
    kind, device, inode, size, modified, changed, content = recorded
    if (stat.S_IFMT(info.st_mode), info.st_dev, info.st_ino) != (kind, device, inode):
        return False
    if stat.S_ISDIR(info.st_mode):
        return True
    if stat.S_ISLNK(info.st_mode) and link != content:
        return False
    return (info.st_size, info.st_mtime_ns) == (size, modified) and (
        moved or info.st_ctime_ns == changed)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def digest(path, uncached=False):
    result = hashlib.blake2b()
    with open(path, "rb") as reader:
        if uncached:    # Read what the device holds, not the pages just written.
            os.posix_fadvise(reader.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
        while chunk := reader.read(CHUNK):
            result.update(chunk)
    return result.digest()


def sync_tree(path):
    """Write a downloaded item to the device."""
    mode = os.lstat(path).st_mode
    if stat.S_ISDIR(mode):
        with os.scandir(path) as entries:
            for entry in entries:
                sync_tree(entry.path)
        sync_directory(path)
    elif stat.S_ISREG(mode):
        with open(path, "rb") as reader:
            os.fsync(reader.fileno())


def contents(path):
    """{relative name: what it holds} of a tree, to compare two copies."""
    found = {}

    def walk(at, relative):
        mode = os.lstat(at).st_mode
        if stat.S_ISDIR(mode):
            found[relative] = "folder"
            with os.scandir(at) as entries:
                for entry in entries:
                    walk(entry.path, f"{relative}/{entry.name}")
        elif stat.S_ISLNK(mode):
            found[relative] = ("link", os.readlink(at))
        elif stat.S_ISREG(mode):
            found[relative] = digest(at)
        else:
            raise Uncertain("a special file cannot be compared")

    walk(path, "")
    return found


def record(path):
    """{path: state} of a tree as it is now."""
    info = os.lstat(path)
    found = {path: state_of(info, os.readlink(path) if stat.S_ISLNK(info.st_mode) else "")}
    if stat.S_ISDIR(info.st_mode):
        with os.scandir(path) as entries:
            for entry in entries:
                found.update(record(entry.path))
    return found


@contextlib.contextmanager
def unused(path):
    """Hold a write lease on a regular file while it is removed: the kernel grants one only if
    no other process has the file open. Filesystems without leases cannot tell."""
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        signal.signal(signal.SIGIO, signal.SIG_IGN)     # A lease break must not kill the helper.
        try:
            fcntl.fcntl(descriptor, fcntl.F_SETLEASE, fcntl.F_WRLCK)
        except OSError as error:
            if error.errno in (errno.EAGAIN, errno.EBUSY):
                raise Uncertain("a file is open in another program") from None
            if error.errno not in (errno.EINVAL, errno.ENOSYS, errno.EOPNOTSUPP):
                raise Uncertain("cannot check whether a file is in use") from None
        yield
    finally:
        os.close(descriptor)


@contextlib.contextmanager
def uninterrupted():
    """Cancel waits: a removal under way finishes or restores, it is not cut in half."""
    received = []
    previous = signal.signal(signal.SIGTERM, lambda *_: received.append(True))
    try:
        yield
    finally:
        signal.signal(signal.SIGTERM, previous)
        if received and callable(previous):
            previous(signal.SIGTERM, None)


def unchanged(manifest, source, at):
    """The tree now at `at` (renamed from `source`) as an ordered list of (path, state), once it
    matches what was copied: same names, same files, none open elsewhere."""
    expected = {at + path[len(source):]: state for path, state in manifest.items()}
    now = record(at)
    if set(now) != set(expected):
        raise Uncertain("the source was modified during the transfer")
    device = now[at][1]
    for path, state in expected.items():
        info = os.lstat(path)
        link = os.readlink(path) if stat.S_ISLNK(info.st_mode) else ""
        if info.st_dev != device or not same(state, info, link, moved=path == at):
            raise Uncertain("the source was modified during the transfer")
        if stat.S_ISDIR(info.st_mode):
            if not os.access(path, os.W_OK | os.X_OK):
                raise Uncertain("a folder of the source is read-only")
        elif stat.S_ISREG(info.st_mode):
            # Read again: some filesystems keep coarse dates.
            if state[6] and digest(path) != state[6]:
                raise Uncertain("the source was modified during the transfer")
            with unused(path):
                pass
    return sorted(expected.items(), reverse=True)    # Children before their folder.


def remove_source(source, manifest, note=lambda *_: None):
    """Remove a source that was copied and verified. It first leaves its name, so that no
    program writes into it by path, then each entry is checked again just before it goes.
    Raises OSError with the originals left in place, at their name whenever it is still free."""
    parent = os.path.dirname(source)
    aside = os.path.join(parent, MOVING + secrets.token_hex(8))
    with uninterrupted():
        note(source, aside)
        rename_noreplace(source, aside)
        removed = set()     # Removing a hard link changes the dates of the file's other names.
        try:
            for path, state in unchanged(manifest, source, aside):
                info = os.lstat(path)
                if stat.S_ISDIR(info.st_mode):
                    os.rmdir(path)      # Fails if something appeared inside.
                    continue
                link = os.readlink(path) if stat.S_ISLNK(info.st_mode) else ""
                with unused(path) if stat.S_ISREG(info.st_mode) else contextlib.nullcontext():
                    if not same(state, os.lstat(path), link, moved=path == aside or state[1:3] in removed):
                        raise Uncertain("the source was modified during the transfer")
                    os.unlink(path)
                    removed.add(state[1:3])
            sync_directory(parent)
        except OSError as error:
            try:
                rename_noreplace(aside, source)
            except OSError:
                raise Uncertain(f"{getattr(error, 'strerror', None) or error}; "
                                f"the remaining originals are in {aside}") from None
            raise


def redundant(partial, source):
    """Whether every byte of a partial copy is still in its source: removing it loses nothing."""
    try:
        mode = os.lstat(partial).st_mode
        other = os.lstat(source).st_mode
        if stat.S_IFMT(mode) != stat.S_IFMT(other):
            return False
        if stat.S_ISDIR(mode):
            with os.scandir(partial) as entries:
                return all(redundant(entry.path, os.path.join(source, entry.name)) for entry in entries)
        if stat.S_ISLNK(mode):
            return os.readlink(partial) == os.readlink(source)
        with open(partial, "rb") as left, open(source, "rb") as right:
            while chunk := left.read(CHUNK):
                if right.read(len(chunk)) != chunk:
                    return False
        return True
    except OSError:
        return False
