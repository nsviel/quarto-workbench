pragma Singleton

import QtQuick
import Quickshell

Singleton {
    // Typography
    readonly property string fontFamily: "Adwaita Sans"
    readonly property string iconFontFamily: "JetBrainsMono Nerd Font"
    readonly property string codeFontFamily: "JetBrainsMono Nerd Font Mono"
    readonly property int controlFontSize: 13
    readonly property int interfaceFontSize: 14
    readonly property int terminalFontSize: 12
    readonly property int popupFontMicro: 9
    readonly property int popupFontMini: 10
    readonly property int popupFontCaption: 11
    readonly property int popupFontSecondary: 12
    readonly property int popupFontBody: 13
    readonly property int popupFontTitle: 14

    // Shared popup layout
    readonly property int popupSpacing: 12
    readonly property int tabMotionDuration: 200
    readonly property int spatialEasing: Easing.InOutCubic
    readonly property int effectsEasing: Easing.OutCubic
    readonly property int controlRadius: 0

    // Control metrics and motion
    readonly property int diagnosticsPopupWidth: 440
    readonly property int diagnosticsPopupHeight: 360
    readonly property int previewCompactWidth: 480
    readonly property int controlHeight: 28
    readonly property int selectionRowHeight: 42
    readonly property int actionHeight: 34
    readonly property int tabHeight: 36
    readonly property int secondaryTabHeight: 28
    readonly property int secondaryTabFontSize: popupFontSecondary
    readonly property int secondaryTabRadius: 4
    readonly property int compactSpacing: 4
    readonly property int controlSpacing: 8
    readonly property int borderWidth: 1
    readonly property int tabUnderline: 2
    readonly property int statusDotSize: 4
    readonly property int iconSize: 16
    readonly property int sliderHandleSize: 12
    readonly property real disabledOpacity: 0.45
    readonly property int feedbackDuration: 120
    readonly property int progressDuration: 180
    readonly property int tooltipFadeDuration: 160
    readonly property int tooltipDelay: 450
    readonly property int tooltipGap: 4
    readonly property int tooltipMargin: 6
    readonly property int tooltipPadding: 8
    readonly property int tooltipMaxWidth: 320
    readonly property int tooltipRowHeight: 18

    // Core palette
    readonly property color surface: "#191919"
    readonly property color surfaceRaised: "#1b1b1b"
    readonly property color surfacePanel: "#0c0c0c"
    readonly property color surfaceWork: "#141516"
    readonly property color surfaceEditor: "#101112"
    readonly property color surfaceTimeline: surfaceEditor
    // A separator that can be dragged.
    readonly property int splitterSize: 5
    readonly property color splitter: border
    readonly property color splitterHover: Qt.alpha(textSecondary, 0.13)
    readonly property color splitterPressed: Qt.alpha(textSecondary, 0.26)
    // The page under a drawing made for a light background.
    readonly property color paper: "#ffffff"
    // QMD source, with the colours of the Bulle theme of Zed (tests/test_workbench.py compares them).
    readonly property color syntaxTitle: "#dce1de"
    readonly property color syntaxKeyword: "#96cbfe"
    readonly property color syntaxLinkText: "#dad085"
    readonly property color syntaxFunction: "#a8ff60"
    readonly property color syntaxAttribute: "#c6c5fe"
    readonly property color syntaxComment: "#7fb069"
    readonly property color syntaxConstant: "#ff73fd"
    readonly property color syntaxPunctuation: "#c5c8c6"
    readonly property color surfaceHover: "#262626"
    readonly property color surfaceControl: "#292929"
    readonly property color secondaryTabSelection: accentSurface
    readonly property color border: "#262626"
    readonly property color scrollbarThumb: Qt.alpha(textSecondary, 0.60)
    readonly property color scrollbarPressed: textSecondary
    readonly property color focusRing: Qt.alpha(accent, 0.72)
    readonly property color modalScrim: "#a0000000"
    readonly property color reviewScrim: "#c0000000"
    readonly property color additionSurface: "#14351f"
    readonly property color treeHover: Qt.alpha(text, 0.045)
    readonly property color dropTargetSurface: Qt.alpha(secondaryTabSelection, 0.90)
    readonly property color buttonDangerHover: "#723b42"
    readonly property color textPrimary: "#d0d0d0"
    readonly property color text: textPrimary
    readonly property color textMuted: "#858585"
    readonly property color textSecondary: "#a8a8a8"
    readonly property color textDim: "#6e6e6e"
    readonly property color accent: "#7ca7cf"
    readonly property color accentSurface: "#304650"
    readonly property color success: "#4CAF50"
    // File type colours are also looked up by name from FileTypes.js.
    readonly property color archive: "#CEAD6D"
    readonly property color pdf: "#CF3738"
    readonly property color code: "#56c8d8"
    readonly property color image: "#b48ef0"
    readonly property color audio: "#e27fb0"
    readonly property color video: "#e8925a"
    readonly property color certificate: "#d9a441"
    // Cover and block titles of the Workbench structure.
    readonly property color structureBlock: "#CBB27B"
    readonly property list<color> timelineBlockHeaders: ["#6d94bb", "#78aa84", "#c3a16b", "#a18bbf", "#65a5ad"]
    readonly property color timelineBlockInk: "#161616"
    readonly property color danger: "#ff1744"
    readonly property color buttonDangerText: danger
    readonly property color dangerSurface: "#3a171b"
    readonly property color accentHover: Qt.lighter(accentSurface, 1.2)
    readonly property color conversationUserSurface: "#354B61"
    readonly property color rowAlternate: "#141414"
    readonly property color rowBase: surfaceWork

    // Functional accents
    readonly property color stateGood: "#84b592"
    readonly property color stateWarning: "#cfa468"
    readonly property color stateNeutral: "#a3adba"

    readonly property color supervisionWarning: "#ffb74d"

    // Thin controls
    readonly property int trackHeight: 4
}
