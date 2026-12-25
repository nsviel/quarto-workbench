import QtQuick

// The two modes of the centre. It only shows the mode it is given and asks for another: the window
// holds it.
SegmentedControl {
    id: modes

    required property bool overview
    signal modeChosen(bool overview)

    entries: [{name: "editorMode", glyph: "\uebf7", tooltip: "Editor"},
        {name: "overviewMode", glyph: "\ueb86", tooltip: "Overview (Ctrl+Shift+O)"}]
    current: overview ? 1 : 0
    onChosen: index => modes.modeChosen(index === 1)
}
