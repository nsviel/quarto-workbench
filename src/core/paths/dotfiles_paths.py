"""Path conventions of Quarto Workbench, Python side of src/core/paths/Paths.qml.

Every base follows the XDG Base Directory specification: an unset, empty or relative variable is ignored and
the documented default is used. Everything written lives under a "quarto-workbench" directory of the base.
The module keeps the name it had in the dotfiles it was copied from.
"""

import os
import stat
import sys
from pathlib import Path

NAMESPACE = "quarto-workbench"
MAIL_DIRECTORY = "quickshell-mail"
MAIL_DIRECTORIES = frozenset({"quickshell-mail", ".thunderbird", "thunderbird", "org.mozilla.Thunderbird",
                              "protonmail", "protonmail-bridge", "protonmail-bridge-v3", "Proton Mail Bridge"})
_DEFAULTS = {
    "XDG_CONFIG_HOME": ".config",
    "XDG_STATE_HOME": ".local/state",
    "XDG_CACHE_HOME": ".cache",
    "XDG_DATA_HOME": ".local/share",
}


def _home(environ):
    home = environ.get("HOME") or os.path.expanduser("~")
    return Path(home)


def xdg_base(name, environ=None):
    """$name when it is an absolute path, else its default under $HOME."""
    environ = os.environ if environ is None else environ
    value = environ.get(name, "")
    if value and os.path.isabs(value):
        return Path(value)
    return _home(environ) / _DEFAULTS[name]


def config_dir(environ=None):
    return xdg_base("XDG_CONFIG_HOME", environ) / NAMESPACE


def state_dir(environ=None):
    return xdg_base("XDG_STATE_HOME", environ) / NAMESPACE


def cache_dir(environ=None):
    return xdg_base("XDG_CACHE_HOME", environ) / NAMESPACE


def profile_path(environ=None):
    return state_dir(environ) / "profile"


def require_trusted_profile():
    marker = profile_path()
    try:
        info = marker.lstat()
    except FileNotFoundError:
        return
    if not stat.S_ISREG(info.st_mode) or marker.read_bytes().rstrip(b"\n") != b"trusted":
        raise ValueError(f"Profile conflict: {marker} does not allow trusted infrastructure commands")


def private_dir(path):
    """Creates path and its missing parents mode 0700; an existing directory keeps its mode."""
    path = Path(path)
    old = os.umask(0o077)
    try:
        path.mkdir(parents=True, exist_ok=True)
    finally:
        os.umask(old)
    return path


def _private_owned(path, uid):
    try:
        info = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISDIR(info.st_mode) and info.st_uid == uid and stat.S_IMODE(info.st_mode) == 0o700


def runtime_dir(environ=None, create=True):
    """$XDG_RUNTIME_DIR/dotfiles, created mode 0700.

    Without a usable XDG_RUNTIME_DIR (absolute, a directory owned by the account, mode 0700) the specification
    asks for a replacement with the same guarantees and a warning: ${TMPDIR:-/tmp}/dotfiles-runtime-<uid>,
    refused when it is a link, foreign or open to others.
    """
    environ = os.environ if environ is None else environ
    uid = os.getuid()
    base = environ.get("XDG_RUNTIME_DIR", "")
    if base and os.path.isabs(base) and _private_owned(base, uid):
        path = Path(base) / NAMESPACE
    else:
        temporary = environ.get("TMPDIR", "")
        temporary = temporary if temporary and os.path.isabs(temporary) else "/tmp"
        path = Path(temporary) / ("%s-runtime-%d" % (NAMESPACE, uid))
        print("dotfiles: XDG_RUNTIME_DIR unusable, using %s" % path, file=sys.stderr)
    if create:
        try:
            os.mkdir(path, 0o700)
        except FileExistsError:
            pass
        if not _private_owned(path, uid):
            raise PermissionError("%s is not a private directory of this account" % path)
    return path
