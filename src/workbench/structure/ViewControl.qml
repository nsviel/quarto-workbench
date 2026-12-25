import QtQuick
import "../layout"
import "../Logic.js" as Logic

// The three modes of Overview. It only shows the mode it is given and asks for another: the window
// holds it.
SegmentedControl {
    id: control

    required property string mode
    signal modeChosen(string mode)

    entries: [["Structure", "󰙅"], ["Blocks", "󰕰"], ["Thumbnails", "󰋩"]]
        .map(([name, glyph]) => ({name: "mode" + name, glyph, tooltip: name}))
    current: Logic.MODES.indexOf(mode)
    segmentWidth: 34
    onChosen: index => control.modeChosen(Logic.MODES[index])
}
