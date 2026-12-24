"""Shared intake and limits for local document preparation."""

import hashlib
import json
import os
from pathlib import Path
import stat
import sys
from urllib.parse import unquote, urlsplit

from assistant_protocol import RequestError

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "paths"))
from dotfiles_paths import MAIL_DIRECTORIES

MAX_DOCUMENT_BYTES = 32 * 1024 * 1024
TEXT_BYTES = 48_000
SHEET_SUFFIXES = {".xlsx", ".ods", ".xls", ".csv", ".tsv"}


def document_digest(data, content):
    digest = hashlib.sha256(data)
    digest.update(json.dumps(content, ensure_ascii=False).encode("utf-8"))
    return digest


def verify_review(options, digest, kind):
    expected = options.get("review")
    if expected and expected != digest:
        raise RequestError(f"The {kind} content changed since review. Refresh the preview before sending.")


def document_suffix(url):
    return Path(unquote(urlsplit(url).path)).suffix.lower()


def document_path(url):
    location = urlsplit(url)
    if (location.scheme != "file" or location.netloc or not location.path.startswith("/")
            or location.query or location.fragment):
        raise RequestError("Choose a local file.")
    path = Path(unquote(location.path))
    try:
        resolved = path.resolve()
    except (OSError, RuntimeError, ValueError) as error:
        raise RequestError("Could not resolve the selected file.") from error
    if MAIL_DIRECTORIES.intersection(path.parts + resolved.parts):
        raise RequestError("Mail storage is private.")
    return path


def document_identity(url):
    try:
        metadata = os.stat(document_path(url))
    except OSError as error:
        raise RequestError("The original timetable is unavailable. Attach it again in a new conversation.") from error
    if not stat.S_ISREG(metadata.st_mode):
        raise RequestError("Choose a regular file.")
    return [metadata.st_dev, metadata.st_ino, metadata.st_size, metadata.st_mtime_ns, metadata.st_ctime_ns]


def read_document(url):
    path = document_path(url)
    try:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK), "rb") as stream:
            if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
                raise RequestError("Choose a regular file.")
            header = stream.read(5)
            structured = header == b"%PDF-" or Path(path).suffix.lower() in SHEET_SUFFIXES
            limit = MAX_DOCUMENT_BYTES if structured else 5 * 1024 * 1024
            data = header + stream.read(limit - len(header) + 1)
    except (OSError, ValueError):
        raise RequestError("Could not read the selected file.")
    if len(data) > limit:
        raise RequestError(f"Choose a file no larger than {limit // (1024 * 1024)} MiB.")
    return data
