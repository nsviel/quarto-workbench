"""Path conventions of Quarto Workbench, Python side of Paths.qml.

Every base follows the XDG Base Directory specification: an unset, empty or relative variable is ignored and
the documented default is used. Everything written lives under a "quarto-workbench" directory of the base.
"""

import os
from pathlib import Path

NAMESPACE = "quarto-workbench"
# Never attached to an assistant request.
MAIL_DIRECTORIES = frozenset({"quickshell-mail", ".thunderbird", "thunderbird", "org.mozilla.Thunderbird",
                              "protonmail", "protonmail-bridge", "protonmail-bridge-v3", "Proton Mail Bridge"})
_DEFAULTS = {
    "XDG_STATE_HOME": ".local/state",
    "XDG_CACHE_HOME": ".cache",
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


def state_dir(environ=None):
    return xdg_base("XDG_STATE_HOME", environ) / NAMESPACE


def cache_dir(environ=None):
    return xdg_base("XDG_CACHE_HOME", environ) / NAMESPACE
