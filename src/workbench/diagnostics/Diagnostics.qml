pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../../ui" as Shared

// The diagnostics at the foot of the tools column: the log of the last render, and what the
// application failed to do. Nothing here comes forward or resizes by itself.
Item {
    id: root

    required property var app
    required property var backend

    readonly property real headerHeight: header.height
    readonly property bool narrow: width < 320

    // Counted as the backend counts them, over the log being shown.
    readonly property var logLines: (backend.renderStatus.log || "").split("\n")
    readonly property int logErrors: Math.max(backend.renderStatus.state === "error" ? 1 : 0,
        logLines.filter(line => /^\s*Error\b/.test(line)).length)
    readonly property int logWarnings: logLines.filter(line => /^\s*Warning\b/.test(line)).length
    readonly property int errors: app.problems.filter(item => item.severity === "error").length
    readonly property int warnings: app.problems.length - errors

    // The errors, then the warnings; nothing at all when there is neither.
    component Counts: Row {
        id: counts
        property int errors: 0
        property int warnings: 0
        spacing: Shared.Config.compactSpacing

        Shared.Caption {
            visible: counts.errors > 0
            text: counts.errors
            color: Shared.Config.danger
            font.pixelSize: Shared.Config.popupFontCaption
        }
        Shared.Caption {
            visible: counts.warnings > 0
            text: counts.warnings
            color: Shared.Config.stateWarning
            font.pixelSize: Shared.Config.popupFontCaption
        }
    }

    component Kind: Shared.PanelTab {
        required property string kind
        required property string label
        required property int errorCount
        required property int warningCount

        variant: Shared.PanelTab.Secondary
        text: root.narrow ? "" : label
        selected: root.app.diagnosticsKind === kind
        Accessible.name: label
        Accessible.description: errorCount + " error(s), " + warningCount + " warning(s)"
        onClicked: root.app.diagnosticsKind = kind
    }

    Rectangle {
        z: -1
        anchors.fill: parent
        anchors.margins: -Shared.Config.compactSpacing
        color: Shared.Config.surfaceWork
    }

    Item {
        id: header
        width: parent.width
        height: Shared.Config.secondaryTabHeight

        Rectangle {
            anchors.fill: parent
            anchors.margins: -Shared.Config.compactSpacing
            anchors.bottomMargin: 0
            color: Shared.Config.surfaceHeader
        }

        RowLayout {
            anchors.fill: parent
            spacing: Shared.Config.compactSpacing

            Kind {
                id: logTab
                kind: "log"
                label: "Render log"
                glyph: "󰦨"
                errorCount: root.logErrors
                warningCount: root.logWarnings
                trailingContent: Component {
                    Counts {
                        objectName: "logCounts"
                        errors: logTab.errorCount
                        warnings: logTab.warningCount
                    }
                }
            }
            Kind {
                id: errorsTab
                kind: "errors"
                label: "Errors"
                glyph: "\uea6c"
                errorCount: root.errors
                warningCount: root.warnings
                trailingContent: Component {
                    Counts {
                        objectName: "errorCounts"
                        errors: errorsTab.errorCount
                        warnings: errorsTab.warningCount
                    }
                }
            }
            Item { Layout.fillWidth: true }
            Shared.PopupActionButton {
                visible: root.app.diagnosticsKind === "errors" && root.app.problems.length > 0
                compact: true
                quiet: true
                implicitHeight: header.height
                hoverColor: Shared.Config.surfaceHover
                glyph: "\ueabf"
                tooltip: "Clear the errors"
                onClicked: root.app.problems = []
            }
        }
    }

    Item {
        anchors.fill: parent
        anchors.topMargin: header.height
        clip: true

        RenderLog {
            anchors.fill: parent
            anchors.margins: Shared.Config.compactSpacing
            visible: root.app.diagnosticsKind === "log"
            backend: root.backend
        }

        // The newest first: it is in sight without scrolling.
        ListView {
            id: list
            objectName: "errorList"
            anchors.fill: parent
            anchors.margins: Shared.Config.compactSpacing
            visible: root.app.diagnosticsKind === "errors"
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            spacing: Shared.Config.compactSpacing
            model: root.app.problems
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: Item {
                id: entry
                required property var modelData
                width: list.width
                height: message.implicitHeight

                Rectangle {
                    width: 2
                    height: parent.height
                    color: entry.modelData.severity === "error" ? Shared.Config.danger : Shared.Config.stateWarning
                }
                TextEdit {
                    id: message
                    x: Shared.Config.controlSpacing
                    width: parent.width - x
                    readOnly: true
                    selectByMouse: true
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    text: entry.modelData.time + "  " + entry.modelData.message
                        + (entry.modelData.count > 1 ? "  ×" + entry.modelData.count : "")
                    color: entry.modelData.severity === "error" ? Shared.Config.textPrimary
                        : Shared.Config.textSecondary
                    selectionColor: Shared.Config.accentSurface
                    font.family: Shared.Config.codeFontFamily
                    font.pixelSize: Shared.Config.popupFontSecondary
                }
            }
        }
        Shared.Caption {
            anchors.centerIn: list
            visible: list.visible && !list.count
            text: "No errors."
            color: Shared.Config.textSecondary
        }
    }
}
