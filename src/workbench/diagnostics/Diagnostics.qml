pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../../ui" as Shared

// Inspect the last render and application problems from the top bar.
Popup {
    id: root

    required property var app
    required property var backend

    signal copyRequested(string text)

    popupType: Popup.Item
    modal: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
    padding: Shared.Config.controlSpacing
    margins: Shared.Config.compactSpacing
    background: Rectangle {
        color: Shared.Config.surfacePanel
        border.color: Shared.Config.border
        border.width: Shared.Config.borderWidth
        radius: Shared.Config.secondaryTabRadius
    }

    // Counted as the backend counts them, over the log being shown.
    readonly property var logLines: (backend.renderStatus.log || "").split("\n")
    readonly property int logErrors: Math.max(backend.renderStatus.state === "error" ? 1 : 0,
        logLines.filter(line => /^\s*Error\b/.test(line)).length)
    readonly property int logWarnings: logLines.filter(line => /^\s*Warning\b/.test(line)).length
    readonly property int errors: app.problems.filter(item => item.severity === "error").length
    readonly property int warnings: app.problems.length - errors

    readonly property bool running: backend.renderStatus.state === "running"
    readonly property color indicatorColor: logErrors + errors > 0 ? Shared.Config.danger
        : running ? Shared.Config.accent
        : logWarnings + warnings > 0 ? Shared.Config.stateWarning : "transparent"
    readonly property string summary: [
        running ? "Rendering" : "",
        logErrors + logWarnings > 0 ? "Render log: " + logErrors + " error(s), " + logWarnings + " warning(s)" : "",
        errors + warnings > 0 ? "Errors: " + errors + " error(s), " + warnings + " warning(s)" : ""
    ].filter(line => line).join("\n")
    readonly property string copyText: app.diagnosticsKind === "log" ? backend.renderStatus.log || ""
        : app.problems.map(root.problemText).join("\n")

    function problemText(problem) {
        return problem.time + "  " + problem.message + (problem.count > 1 ? "  ×" + problem.count : "");
    }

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
        text: label
        selected: root.app.diagnosticsKind === kind
        Accessible.name: label
        Accessible.description: errorCount + " error(s), " + warningCount + " warning(s)"
        onClicked: root.app.diagnosticsKind = kind
    }

    contentItem: ColumnLayout {
        objectName: "diagnosticsContent"
        spacing: Shared.Config.compactSpacing

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing
            Shared.Caption {
                Layout.fillWidth: true
                text: "Diagnostics"
                font.pixelSize: Shared.Config.popupFontTitle
                font.bold: true
            }
            Shared.PopupActionButton {
                compact: true
                quiet: true
                glyph: "󰆏"
                tooltip: "Copy diagnostics"
                enabled: root.copyText !== ""
                onClicked: root.copyRequested(root.copyText)
            }
            Shared.PopupActionButton {
                compact: true
                quiet: true
                glyph: "×"
                tooltip: "Close diagnostics"
                onClicked: root.close()
            }
        }

        RowLayout {
            Layout.fillWidth: true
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
                glyph: "\ueabf"
                tooltip: "Clear the errors"
                onClicked: root.app.problems = []
            }
        }

        Shared.Separator { Layout.fillWidth: true }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            RenderLog {
                objectName: "renderLog"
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
                        text: root.problemText(entry.modelData)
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
}
