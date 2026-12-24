//@ pragma Env QS_NO_RELOAD_POPUP=1
pragma ComponentBehavior: Bound

// Quarto Workbench: a separate Quickshell instance with one ordinary window.
// Started by bin/quarto-workbench. See docs/quarto-workbench.md.

import Quickshell
import QtQuick
import "./src/workbench"

ShellRoot {
    // An editor with unsaved typing, sessions and terminals is not rebuilt under the user when the
    // repository changes: a new version is taken up at the next opening.
    Component.onCompleted: Quickshell.watchFiles = false

    WorkbenchWindow {}
}
