pragma Singleton

import QtQuick
import Quickshell

// Path conventions of the repository (docs/architecture/chemins.md), QML side of lib/core/paths.sh and
// lib/infrastructure/dotfiles_paths.py. An unset, empty or relative XDG variable is ignored (XDG Base Directory
// specification). State never depends on the path the shell was launched from, unlike Quickshell.statePath():
// tests isolate it by pointing HOME and the XDG variables at temporary directories.
Singleton {
    readonly property string home: Quickshell.env("HOME") || ""

    function xdgBase(name, fallback) {
        const value = Quickshell.env(name) || "";
        return value.startsWith("/") ? value : home + "/" + fallback;
    }

    readonly property string configDir: xdgBase("XDG_CONFIG_HOME", ".config") + "/quarto-workbench"
    readonly property string stateDir: xdgBase("XDG_STATE_HOME", ".local/state") + "/quarto-workbench"
    readonly property string cacheDir: xdgBase("XDG_CACHE_HOME", ".cache") + "/quarto-workbench"

    // Files the shell writes and keeps (FileView creates the missing directories on save).
    function quickshellState(name) {
        return stateDir + "/quickshell/" + name;
    }
}
