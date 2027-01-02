pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../../ui" as Shared

// Adapted from Organide's ProviderUsage.qml, with Workbench quota observations.
Flickable {
    id: root
    required property string provider
    required property var windows
    property bool tooltipsEnabled: true

    implicitHeight: Shared.Config.controlHeight
    implicitWidth: details.implicitWidth
    contentWidth: Math.max(width, details.implicitWidth)
    contentHeight: height
    clip: true
    flickableDirection: Flickable.HorizontalFlick
    boundsBehavior: Flickable.StopAtBounds

    Row {
        id: details
        x: Math.max(0, root.width - implicitWidth)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Shared.Config.controlSpacing

        Text {
            visible: root.windows.length === 0
            text: "Usage —"
            color: Shared.Config.textMuted
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption

            HoverHandler { id: unavailableHover }
            Shared.StatusTooltip {
                visible: root.tooltipsEnabled && unavailableHover.hovered
                text: root.provider === "claude"
                    ? "Claude Code did not report quota windows for this session."
                    : "Codex has not reported a quota window."
            }
        }

        Repeater {
            model: root.windows
            delegate: Column {
                id: meter
                required property var modelData
                spacing: Shared.Config.compactSpacing
                readonly property string remaining: modelData.remaining === null
                    ? "—" : Number(modelData.remaining.toFixed(1)) + "%"
                readonly property color ink: modelData.remaining === null ? Shared.Config.stateNeutral
                    : modelData.remaining <= 20 ? Shared.Config.danger
                    : modelData.remaining < 50 ? Shared.Config.stateWarning : Shared.Config.stateGood

                RowLayout {
                    id: labels
                    width: Math.max(58, implicitWidth)
                    spacing: Shared.Config.controlSpacing

                    Text {
                        text: meter.modelData.window
                        textFormat: Text.PlainText
                        color: Shared.Config.textSecondary
                        font.family: Shared.Config.fontFamily
                        font.pixelSize: Shared.Config.popupFontCaption
                    }
                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignRight
                        text: meter.remaining
                        color: Shared.Config.textPrimary
                        font.family: Shared.Config.fontFamily
                        font.pixelSize: Shared.Config.popupFontCaption
                    }
                }

                Shared.Gauge {
                    width: labels.width
                    fraction: (meter.modelData.remaining ?? 0) / 100
                    accent: meter.ink
                }

                HoverHandler { id: quotaHover }
                Shared.StatusTooltip {
                    visible: root.tooltipsEnabled && quotaHover.hovered
                    text: {
                        const row = meter.modelData;
                        const remaining = row.remaining === null ? "Remaining quota unavailable"
                            : meter.remaining + " remaining";
                        const reset = row.resetsAt > 0
                            ? "Resets " + Qt.locale("en_GB").toString(new Date(row.resetsAt * 1000), "ddd, MMM d HH:mm")
                            : "Reset time unavailable";
                        return row.window + " · " + remaining + "\n" + reset + "\nReported "
                            + Qt.locale("en_GB").toString(new Date(row.observedAt), "ddd, MMM d HH:mm");
                    }
                }
            }
        }
    }
}
