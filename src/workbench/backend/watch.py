"""The folders of the open project, watched with inotify for what may change its presentations.

Events only say when to look again, and which names moved where: the project is then listed anew.
"""

import ctypes
import os
import struct
import time

ATTRIB, CLOSE_WRITE, MOVED_FROM, MOVED_TO, CREATE, DELETE = 0x4, 0x8, 0x40, 0x80, 0x100, 0x200
DELETE_SELF, MOVE_SELF, OVERFLOW, ISDIR, ONLYDIR = 0x400, 0x800, 0x4000, 0x40000000, 0x01000000
MASK = CLOSE_WRITE | MOVED_FROM | MOVED_TO | CREATE | DELETE | DELETE_SELF | MOVE_SELF | ONLYDIR
CONFIGURATION = ("_quarto.yml", "_metadata.yml")
HEADER = struct.Struct("iIII")
# A burst of events, such as a checkout, is looked at once, and not later than this.
QUIET, LATEST = 0.3, 2.0
LIMIT = 4096


class Watcher:
    def __init__(self, ignored, all_files=False, relevant=None):
        """`ignored` are the names of the folders that hold nothing listed."""
        self.ignored = ignored
        self.all_files = all_files
        self.relevant = relevant
        self.library = ctypes.CDLL(None, use_errno=True)
        self.descriptor = self.library.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
        self.folders = {}           # watch -> (folder, whether it belongs to the project)
        self.sources = {}           # cookie of a move -> the path it left
        self.moves = []             # (old path, new path), in the order seen
        self.since = self.due = None

    def fileno(self):
        return self.descriptor

    def watch(self, inside, above=()):
        """Watch these folders and no others; those `above` the project only for configuration.

        False when some could not be watched.
        """
        wanted = [(str(folder), True) for folder in inside] + [(str(folder), False) for folder in above]
        folders, complete = {}, self.descriptor >= 0 and len(wanted) <= LIMIT
        for folder, belongs in wanted[:LIMIT]:
            watch = self.library.inotify_add_watch(self.descriptor, os.fsencode(folder),
                                                   MASK | (ATTRIB if self.relevant else 0))
            if watch >= 0:
                folders[watch] = (folder, belongs)
            else:
                complete = False
        # A folder renamed keeps its watch, which is given its new name above.
        for watch in self.folders.keys() - folders.keys():
            self.library.inotify_rm_watch(self.descriptor, watch)
        self.folders = folders
        return complete

    def mark(self):
        now = time.monotonic()
        self.since = self.since or now
        self.due = min(now + QUIET, self.since + LATEST)

    def read(self):
        try:
            data = os.read(self.descriptor, 1 << 16)
        except OSError:
            return
        offset = 0
        while offset + HEADER.size <= len(data):
            watch, mask, cookie, length = HEADER.unpack_from(data, offset)
            offset += HEADER.size
            name = os.fsdecode(data[offset:offset + length].rstrip(b"\0"))
            offset += length
            if mask & OVERFLOW:
                self.mark()
            if watch in self.folders:
                self.note(*self.folders[watch], mask, cookie, name)

    def note(self, folder, belongs, mask, cookie, name):
        if mask & (DELETE_SELF | MOVE_SELF):
            if belongs:
                self.mark()
            return
        if self.all_files:
            if belongs and (self.relevant(folder, name) if self.relevant else
                            not name.startswith(".") and name not in self.ignored):
                self.mark()
            return
        path = os.path.join(folder, name)
        if name in CONFIGURATION:
            self.mark()
        if not belongs or name.startswith((".", "_")):
            # The temporary file of a save that replaces a document is such a name.
            if belongs and mask & ISDIR:
                self.mark()
            return
        if mask & MOVED_FROM:
            self.sources[cookie] = path
        elif mask & MOVED_TO and cookie in self.sources:
            self.moves.append((self.sources.pop(cookie), path))
        if (name not in self.ignored if mask & ISDIR else name.endswith(".qmd")) \
                or mask & MOVED_TO and self.moves and self.moves[-1][1] == path:
            self.mark()

    def timeout(self, longest):
        return longest if self.due is None else max(0, min(longest, self.due - time.monotonic()))

    def take(self):
        """The moves seen, once it is time to look again; else None."""
        if self.due is None or time.monotonic() < self.due:
            return None
        moves, self.moves, self.sources, self.since, self.due = self.moves, [], {}, None, None
        return moves


def moved(path, moves):
    """Where `path` is after these moves of files and folders."""
    for old, new in moves:
        if path == old or path.startswith(old + os.sep):
            path = new + path[len(old):]
    return path
