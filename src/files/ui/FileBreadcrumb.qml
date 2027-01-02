pragma ComponentBehavior: Bound

import QtQuick
import "../../ui" as Shared

// Path of a location as clickable segments, typed on demand. It knows no source of files:
// the host gives the segments and the path, and answers the signals.
FocusScope {
    id: breadcrumb

    property var segments: []           // [{ label, location }], from the root to the current one.
    property string path: ""            // The same location as editable text.
    property bool editing: false
    property string initial: ""         // Text when the edit started.

    signal activated(string location)   // A parent segment was chosen.
    signal accepted(string text)        // A different path was typed.
    signal dismissed()                  // The keyboard goes back to the host.

    readonly property int padding: Shared.Config.compactSpacing
    readonly property int freeWidth: 24     // Always left to double-click, however long the path.
    readonly property int separatorWidth: 12
    readonly property real room: width - 2 * padding - freeWidth

    implicitWidth: 0
    implicitHeight: Shared.Config.controlHeight

    FontMetrics {
        id: metrics
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }
    function segmentWidth(label) { return Math.ceil(metrics.advanceWidth(label)) + 2 * padding + 2; }

    // Index of the first segment shown after the root: the ones in between become "…".
    readonly property int tail: {
        const count = segments.length;
        if (count < 3)
            return 1;
        const widths = segments.map(segment => segmentWidth(segment.label) + separatorWidth);
        const ellipsis = segmentWidth("…") + separatorWidth;
        let used = widths[0] - separatorWidth + widths[count - 1];
        let first = count - 1;
        while (first > 1 && used + widths[first - 1] + (first > 2 ? ellipsis : 0) <= room)
            used += widths[--first];
        return first;
    }
    readonly property var shown: {
        if (segments.length < 2 || tail === 1)
            return segments;
        // "…" leads to the closest of the hidden folders.
        return [segments[0], { label: "…", location: segments[tail - 1].location }]
            .concat(segments.slice(tail));
    }

    function edit(text) {
        if (text === undefined && editing) {
            field.selectAll();
            return;
        }
        initial = path;
        field.text = text ?? path;
        editing = true;
        field.forceActiveFocus();
        field.selectAll();
    }
    // A double-click on a parent goes there first: an untouched field follows the arrival.
    onPathChanged: {
        if (editing && field.text === initial) {
            initial = path;
            field.text = path;
            field.selectAll();
        }
    }
    function leave() {
        editing = false;
        dismissed();
    }

    Rectangle {
        anchors.fill: parent
        visible: !breadcrumb.editing
        radius: Shared.Config.controlRadius
        color: Shared.Config.surfaceRaised
        border.width: Shared.Config.borderWidth
        border.color: Shared.Config.border
    }
    MouseArea {
        anchors.fill: parent
        enabled: !breadcrumb.editing
        onDoubleClicked: breadcrumb.edit()
    }
    Row {
        id: row
        x: breadcrumb.padding
        height: parent.height
        visible: !breadcrumb.editing

        Repeater {
            model: breadcrumb.shown
            delegate: Row {
                id: crumb
                required property var modelData
                required property int index
                readonly property bool last: index === breadcrumb.shown.length - 1
                height: row.height

                Text {
                    visible: crumb.index > 0
                    width: breadcrumb.separatorWidth
                    height: parent.height
                    text: "󰅂"
                    color: Shared.Config.textMuted
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    font.family: Shared.Config.iconFontFamily
                    font.pixelSize: Shared.Config.popupFontSecondary
                }
                Shared.PopupActionButton {
                    readonly property real wanted: breadcrumb.segmentWidth(crumb.modelData.label)
                    anchors.verticalCenter: parent.verticalCenter
                    quiet: true
                    text: crumb.modelData.label
                    tooltip: crumb.modelData.label === "…" || width < wanted ? breadcrumb.path : ""
                    Accessible.name: crumb.modelData.label
                    foreground: crumb.last ? Shared.Config.textPrimary : Shared.Config.textSecondary
                    padding: 0
                    leftPadding: breadcrumb.padding
                    rightPadding: breadcrumb.padding
                    height: breadcrumb.height - 2 * (Shared.Config.borderWidth + 1)
                    // Only the current folder can be too long once the middle is folded.
                    width: !crumb.last ? wanted : Math.max(0, Math.min(wanted,
                        breadcrumb.room + breadcrumb.padding - crumb.parent.x - crumb.x - x))
                    onClicked: {
                        if (!crumb.last)
                            breadcrumb.activated(crumb.modelData.location);
                    }
                    onDoubleClicked: breadcrumb.edit()
                    Keys.onReturnPressed: clicked()
                    Keys.onEnterPressed: clicked()
                    Keys.onEscapePressed: breadcrumb.dismissed()
                }
            }
        }
    }
    Shared.ThemeField {
        id: field
        anchors.fill: parent
        visible: breadcrumb.editing
        focus: true
        Accessible.name: "Path"
        onAccepted: {
            const typed = text;
            breadcrumb.leave();
            if (typed.trim() !== "" && typed !== breadcrumb.initial)
                breadcrumb.accepted(typed);
        }
        onActiveFocusChanged: if (!activeFocus) breadcrumb.editing = false
        Keys.onEscapePressed: breadcrumb.leave()
    }
}
