pragma Singleton

import QtQuick
import Quickshell

Singleton {
    // Typography
    readonly property string fontFamily: "JetBrainsMono Nerd Font"
    readonly property int barFontSize: 13
    readonly property int barIconSpacing: 6
    readonly property int popupFontMicro: 9
    readonly property int popupFontMini: 10
    readonly property int popupFontTiny: 10
    readonly property int popupFontCaption: 11
    readonly property int popupFontSecondary: 12
    readonly property int popupFontBody: 13
    readonly property int popupFontTitle: 14

    // Shared popup layout
    readonly property int popupPadding: 16
    readonly property int popupSpacing: 12
    readonly property int popupAnimationDuration: 400
    readonly property int popupCloseAnimationDuration: 350
    readonly property int popupHandoffDuration: 400
    // Switch to "caelestia" to compare the original expressive spatial curve.
    readonly property string popupSpatialProfile: "monotone"
    readonly property vector4d popupCaelestiaBezier: Qt.vector4d(0.38, 1.21, 0.22, 1)
    readonly property real popupSpatialLead: 1
    readonly property int contentEnterDuration: 200
    readonly property int contentExitDuration: 150
    readonly property int notificationMotionDuration: 300
    readonly property int tabMotionDuration: 200
    readonly property int spatialEasing: Easing.InOutCubic
    readonly property int effectsEasing: Easing.OutCubic
    readonly property int controlRadius: 0
    readonly property int popupDefaultWidth: 420
    readonly property int popupDefaultHeight: 320
    readonly property int edgePopupDefaultWidth: 620
    readonly property int edgePopupDefaultHeight: 520
    readonly property int popupCornerRadius: 28
    readonly property int notificationWidth: 400

    // Control metrics and motion
    readonly property int controlHeight: 28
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
    readonly property int toggleWidth: 38
    readonly property int toggleHeight: 20
    readonly property int toggleInset: 3
    readonly property real disabledOpacity: 0.45
    readonly property int feedbackDuration: 120
    readonly property int toggleDuration: 140
    readonly property int progressDuration: 180
    readonly property int tooltipFadeDuration: 160
    readonly property int tooltipDelay: 450
    readonly property int tooltipGap: 4
    readonly property int tooltipMargin: 6
    readonly property int tooltipPadding: 8
    readonly property int tooltipMaxWidth: 320
    readonly property int tooltipRowHeight: 18

    // Core palette
    // A window made of several work areas (Quarto Workbench) sets this: surfaces told apart by their
    // lightness, neutral texts and a desaturated blue. The bar keeps the other value of each token.
    property bool layered: false
    readonly property color surface: layered ? "#1A1A1A" : "#0b0b0b"
    readonly property bool surfaceShadowEnabled: false
    readonly property real surfaceShadowRange: 18
    readonly property real surfaceShadowOpacity: 0.22
    readonly property color surfaceShadowColor: "#000000"
    readonly property color surfaceRaised: "#1b1b1b"
    // From the window up: panels, then the areas one writes in, then their headers.
    readonly property color surfacePanel: layered ? "#1A1A1A" : surface
    readonly property color surfaceWork: layered ? "#0F0F0F" : surface
    // Under a tree of the structure, and the areas of its open blocks, recessed in it.
    readonly property color surfaceStructure: layered ? "#171717" : surface
    readonly property color surfaceStructureBlock: layered ? "#121212" : rowAlternate
    // The bar of the window, over the headers of the panes.
    readonly property color surfaceTopBar: layered ? "#232527" : surfaceHeader
    // Around the slide shown.
    readonly property color surfaceViewport: layered ? "#000000" : surfaceRaised
    readonly property color surfaceHeader: layered ? "#1E2022" : surfaceRaised
    // A separator that can be dragged.
    readonly property color splitter: layered ? "#303537" : border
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
    readonly property color surfaceHover: layered ? "#262626" : "#242424"
    readonly property color surfaceControl: "#292929"
    readonly property color secondaryTabSelection: surfaceControl
    readonly property color border: layered ? "#303537" : "#333333"
    readonly property color buttonBackground: "#181e27"
    readonly property color buttonHover: "#303844"
    readonly property color buttonDangerHover: "#723b42"
    readonly property color buttonBorder: "#343c49"
    readonly property color textPrimary: layered ? "#d0d0d0" : "#ffffff"
    readonly property color text: layered ? "#d0d0d0" : "#d8dee9"
    readonly property color textMuted: layered ? "#858585" : "#777777"
    readonly property color textSecondary: layered ? "#a8a8a8" : "#b0b6bf"
    readonly property color textDim: layered ? "#6e6e6e" : "#666666"
    readonly property color textDisabled: "#555555"
    readonly property color accent: layered ? "#7ca7cf" : "#5da9e9"
    readonly property color accentSurface: layered ? "#254155" : "#365f86"
    readonly property color success: "#4CAF50"
    readonly property color archive: "#CEAD6D"
    readonly property color pdf: "#CF3738"
    readonly property color code: "#56c8d8"
    readonly property color image: "#b48ef0"
    readonly property color audio: "#e27fb0"
    readonly property color video: "#e8925a"
    readonly property color certificate: "#d9a441"
    // Cover and block titles of the Workbench structure.
    readonly property color structureBlock: layered ? "#CBB27B" : archive
    readonly property list<color> timelineBlockHeaders: ["#63b5ff", "#61d78a", "#ffc465", "#c5a0ff", "#58d8e6"]
    readonly property color timelineBlockInk: "#161616"
    readonly property color danger: "#ff1744"
    readonly property color buttonDangerText: danger
    readonly property color dangerSurface: "#3a171b"
    // A destructive icon that sits in every row of a list: visible without shouting.
    readonly property color dangerPale: "#cc938a"
    readonly property color vpnConnectedSurface: "#172D21"
    readonly property color vpnDisconnectedSurface: "#321C1E"

    readonly property color barHover: "#0081ff"
    readonly property color accentHover: layered ? "#31506b" : "#4779a8"
    readonly property color conversationUserSurface: layered ? "#253c50" : "#354b61"
    readonly property color rowAlternate: "#141414"
    readonly property color rowBase: "#0f0f0f"
    readonly property color performanceCpu: accent
    readonly property color performanceMemory: "#a78bfa"
    readonly property color performanceGpu: "#76b900"
    readonly property color performanceStorage: "#f59e0b"

    // Functional accents
    readonly property color accentVolume: performanceCpu
    readonly property color accentMicrophone: performanceMemory
    readonly property color accentBrightness: performanceStorage
    readonly property color stateGood: "#84b592"
    readonly property color stateWarning: "#cfa468"
    readonly property color stateNeutral: "#a3adba"

    // Domain palettes
    readonly property color weatherSun: "#f9d65c"
    readonly property color weatherTemperatureLow: "#3b82f6"
    readonly property color weatherTemperatureMid: "#ff9f43"
    readonly property color weatherTemperatureHigh: "#ef4444"
    readonly property color weatherDailyHigh: "#ff6b6b"
    readonly property color weatherAirQualityGood: "#a5d6a7"
    readonly property color weatherAirQualityPoor: "#ffb454"
    readonly property color supervisionWarning: "#ffb74d"
    readonly property color agendaPast: "#666666"
    readonly property color agendaOnEvent: "#111111"
    readonly property color agendaTodaySurface: "#101c29"

    // Thin controls (sliders, gauges)
    readonly property int trackHeight: 4
    readonly property int summaryGaugeHeight: 8
    readonly property int rowHeight: 46
}
