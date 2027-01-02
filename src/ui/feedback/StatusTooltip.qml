pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Window
import QtQuick.Controls as Controls
import ".." as Shared
import "TooltipLogic.js" as Logic

// The tooltip of the whole shell. Declare it as a child of the item it describes and drive `visible` from the
// hover state of that item; the delay, the fade and the placement are handled here.
//
// variant "text":   `text`, wrapped to tooltipMaxWidth.
// variant "states": a verdict header (`title`, `verdict`), compact rows and the freshness of the observations.
//   rows: [{ label, verdict, value, tone, details: [{ text, tone }] }]
//   observedAt: ms since the epoch of the oldest observation, 0 when unknown.
// Verdicts and tones: ok, warning, error, unknown, inactive; tones also accept text and muted.
Item {
    id: root

    property Item target: parent
    property string text: ""
    property int delay: Shared.Config.tooltipDelay
    readonly property bool opened: visible && (delay <= 0 || elapsed)
    readonly property alias contentItem: content
    readonly property int padding: Shared.Config.tooltipPadding
    property bool elapsed: false
    property string variant: "text"
    property string title: ""
    property string verdict: "unknown"
    property string verdictText: ""
    property var rows: []
    property real observedAt: 0
    property string prefer: "above"
    readonly property bool states: variant === "states"

    // Window geometry of the target and size of the window, refreshed while the tooltip is shown.
    property point origin: Qt.point(0, 0)
    readonly property size bounds: Qt.size(probe.windowWidth, probe.windowHeight)
    readonly property real pixelRatio: probe.screenRatio
    property real now: Date.now()
    readonly property var placement: Logic.place(
        { x: origin.x, y: origin.y, width: target?.width ?? 0, height: target?.height ?? 0 },
        { width: width, height: implicitHeight }, bounds,
        { gap: Shared.Config.tooltipGap, margin: Shared.Config.tooltipMargin, ratio: pixelRatio, prefer: prefer })

    function toneColor(tone) {
        switch (tone) {
        case "ok": return Shared.Config.success;
        case "warning": return Shared.Config.supervisionWarning;
        case "error": return Shared.Config.danger;
        case "inactive": return Shared.Config.textDim;
        case "muted": return Shared.Config.textSecondary;
        case "unknown": return Shared.Config.textMuted;
        default: return Shared.Config.text;
        }
    }

    function statesWidth() {
        const gap = Shared.Config.controlSpacing;
        let width = titleMetrics.advanceWidth(title) + gap + captionMetrics.advanceWidth(verdictText);
        for (const row of rows) {
            width = Math.max(width, rowMetrics.advanceWidth(row.label) + gap + rowMetrics.advanceWidth(row.value ?? ""));
            for (const detail of row.details ?? [])
                width = Math.max(width, captionMetrics.advanceWidth(detail.text));
        }
        return Math.ceil(width);
    }

    function refresh() {
        if (!target)
            return;
        const point = target.mapToItem(null, 0, 0);
        if (point.x !== origin.x || point.y !== origin.y)
            origin = point;
        now = Date.now();
    }

    implicitWidth: Math.min(Shared.Config.tooltipMaxWidth,
        (states ? statesWidth() : measure.implicitWidth) + 2 * padding)
    implicitHeight: content.implicitHeight + 2 * padding
    width: Logic.fitWidth(implicitWidth, bounds.width, Shared.Config.tooltipMargin)
    height: placement.height

    onVisibleChanged: {
        elapsed = false;
        if (visible)
            refresh();
    }
    onOpenedChanged: if (opened) refresh()

    Timer {
        interval: root.delay
        running: root.visible && root.delay > 0 && !root.elapsed
        onTriggered: root.elapsed = true
    }

    Connections {
        target: root.visible ? root.target : null
        function onXChanged() { root.refresh(); }
        function onYChanged() { root.refresh(); }
    }

    Timer {
        interval: 100
        repeat: true
        running: root.visible
        onTriggered: root.refresh()
    }

    // Lives in the target so that the window and the screen of the target can be read.
    Item {
        id: probe
        parent: root.target
        visible: false
        readonly property real windowWidth: Window.width
        readonly property real windowHeight: Window.height
        readonly property real screenRatio: Screen.devicePixelRatio
    }

    // A Popup receives presses in its bounds even with enabled set to false.
    // Paint in the overlay with an Item that has no input handlers.
    Rectangle {
        id: bubble
        parent: root.target?.Controls.Overlay.overlay ?? probe.Window.window?.contentItem ?? null
        readonly property point position: parent
            ? parent.mapFromItem(null, root.placement.x, root.placement.y) : Qt.point(0, 0)
        x: position.x
        y: position.y
        width: root.width
        height: root.height
        enabled: false
        visible: opacity > 0
        opacity: root.opened ? 1 : 0
        z: 1100
        color: Shared.Config.surfaceRaised
        border.width: Shared.Config.borderWidth
        border.color: Shared.Config.border
        radius: Shared.Config.controlRadius

        Behavior on opacity {
            NumberAnimation {
                duration: Shared.Config.tooltipFadeDuration
                easing.type: Shared.Config.effectsEasing
            }
        }
    }

    FontMetrics {
        id: titleMetrics
        font: header.font
    }

    FontMetrics {
        id: rowMetrics
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }

    FontMetrics {
        id: captionMetrics
        font: measure.font
    }

    Item {
        id: content
        parent: bubble
        anchors.fill: parent
        anchors.margins: root.padding
        implicitHeight: root.states ? statesColumn.implicitHeight : label.implicitHeight
        clip: true

        Text {
            id: measure
            visible: false
            text: root.text
            textFormat: Text.PlainText
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption
        }

        Text {
            id: label
            visible: !root.states
            width: parent.width
            text: root.text
            textFormat: Text.PlainText
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            color: Shared.Config.text
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption
        }

        Column {
            id: statesColumn
            visible: root.states
            width: parent.width
            spacing: Shared.Config.compactSpacing

            Item {
                width: parent.width
                height: Shared.Config.tooltipRowHeight

                Text {
                    anchors.left: parent.left
                    anchors.right: verdictLabel.left
                    anchors.rightMargin: Shared.Config.controlSpacing
                    anchors.verticalCenter: parent.verticalCenter
                    id: header
                    text: root.title
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    color: Shared.Config.textPrimary
                    font.family: Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontSecondary
                    font.bold: true
                }

                Text {
                    id: verdictLabel
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.verdictText
                    textFormat: Text.PlainText
                    color: root.toneColor(root.verdict)
                    font.family: Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontCaption
                }
            }

            Rectangle {
                width: parent.width
                height: Shared.Config.borderWidth
                color: Shared.Config.border
            }

            Repeater {
                model: root.rows

                delegate: Column {
                    id: row
                    required property var modelData
                    readonly property var details: modelData.details ?? []
                    width: statesColumn.width

                    Item {
                        width: parent.width
                        height: Shared.Config.tooltipRowHeight

                        Text {
                            id: rowLabel
                            anchors.left: parent.left
                            anchors.right: value.left
                            anchors.rightMargin: Shared.Config.controlSpacing
                            anchors.verticalCenter: parent.verticalCenter
                            text: row.modelData.label
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            color: row.modelData.verdict === "inactive" || row.modelData.verdict === "unknown"
                                ? Shared.Config.textSecondary : Shared.Config.text
                            font.family: Shared.Config.fontFamily
                            font.pixelSize: Shared.Config.popupFontSecondary
                        }

                        Text {
                            id: value
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(implicitWidth, Math.max(0, parent.width - Shared.Config.controlSpacing
                                - Math.min(rowLabel.implicitWidth, parent.width * 0.4)))
                            text: row.modelData.value ?? ""
                            elide: Text.ElideRight
                            horizontalAlignment: Text.AlignRight
                            textFormat: Text.PlainText
                            color: root.toneColor(row.modelData.tone ?? row.modelData.verdict)
                            font.family: Shared.Config.fontFamily
                            font.pixelSize: Shared.Config.popupFontSecondary
                        }
                    }

                    Repeater {
                        model: row.details

                        delegate: Text {
                            required property var modelData
                            width: row.width
                            maximumLineCount: 2
                            elide: Text.ElideRight
                            text: modelData.text
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                            color: root.toneColor(modelData.tone ?? "muted")
                            font.family: Shared.Config.fontFamily
                            font.pixelSize: Shared.Config.popupFontCaption
                        }
                    }
                }
            }

            Rectangle {
                visible: root.observedAt > 0
                width: parent.width
                height: Shared.Config.borderWidth
                color: Shared.Config.border
            }

            Text {
                visible: root.observedAt > 0
                width: parent.width
                text: "Checked " + Logic.formatAge(root.now - root.observedAt)
                textFormat: Text.PlainText
                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                color: Shared.Config.textMuted
                font.family: Shared.Config.fontFamily
                font.pixelSize: Shared.Config.popupFontCaption
            }
        }
    }
}
