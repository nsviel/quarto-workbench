pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../ui" as Shared
import "layout"

// Enlarged rendering of the current slide, with its quiz states and fragments.
ColumnLayout {
    id: root

    required property var backend
    required property var app
    property var slide: null        // {doc, hash}
    property int part: -1           // of a slide with several ones: the one to show
    property int step: 0
    property int fragment: -1
    property var exact: null        // capture with a chosen number of fragments
    property bool open: true
    property bool maximized: false
    property string detail: ""      // which slide of which presentation, where the panes around do not say
    signal toggled()
    signal maximizeRequested()
    readonly property var images: slide ? backend.thumbs[slide.doc]?.[slide.hash] ?? [] : []
    readonly property string image: exact ? exact.path : images[Math.min(step, images.length - 1)] ?? ""

    property bool toLastState: false    // set when stepping back into the previous slide

    onSlideChanged: {
        const back = toLastState && slide;
        step = back ? Math.max(0, (backend.thumbs[slide.doc]?.[slide.hash]?.length ?? 1) - 1)
            : Math.max(0, part);
        toLastState = false;
        fragment = -1;
        exact = null;
        if (back)
            app.showPart(step);
    }
    onPartChanged: if (step !== Math.max(0, part)) {
        step = Math.max(0, part);
        fragment = -1;
        exact = null;
    }
    onImagesChanged: exact = null

    // The states of a quiz slide first, then the neighbouring slide.
    function go(direction) {
        const next = step + direction;
        if (next >= 0 && next < images.length) {
            step = next;
            exact = null;
            app.showPart(next);
            return;
        }
        const id = app.neighbourSlide(direction);
        if (!id)
            return;
        toLastState = direction < 0;
        app.showSlide(id);
    }

    readonly property string renderState: backend.crash || backend.renderStatus.state === "error" ? "Error"
        : backend.renderStatus.state === "running" ? "Rendering"
        : app.sourcePending || backend.renderStatus.state !== "ok" ? "Outdated" : "Up to date"
    readonly property var position: slide ? backend.positions[slide.doc]?.[slide.hash] : undefined

    function request(nextStep, nextFragment) {
        if (!slide)
            return;
        backend.send("preview", {doc: slide.doc, hash: slide.hash, step: nextStep, fragment: nextFragment});
    }

    function received(event) {
        if (event.type !== "preview" || !slide || event.doc !== slide.doc || event.hash !== slide.hash)
            return;
        step = event.step;
        fragment = event.fragment;
        fragments = event.fragments;
        exact = event;
    }
    property int fragments: 0

    // Height at which the slide takes the whole width, its controls right under it.
    function heightFor(wide) {
        return header.implicitHeight + wide / frame.ratio + controls.implicitHeight + 2 * spacing;
    }

    spacing: Shared.Config.compactSpacing

    // While the pointer is over the panel, ← and → browse the slides and ↑ and ↓ move in the
    // structure; the keyboard then goes back to where it was.
    property Item focusBefore: null
    Keys.onLeftPressed: go(-1)
    Keys.onRightPressed: go(1)
    Keys.onUpPressed: event => app.walk(-1, event.modifiers & Qt.ShiftModifier)
    Keys.onDownPressed: event => app.walk(1, event.modifiers & Qt.ShiftModifier)
    HoverHandler {
        onHoveredChanged: {
            if (hovered && !root.Window.activeFocusItem?.keepsKeyboard) {
                root.focusBefore = root.Window.activeFocusItem;
                root.forceActiveFocus();
            } else if (root.focus) {        // still ours, even if the window was left too
                root.focus = false;
                root.focusBefore?.forceActiveFocus();
            }
        }
    }

    PaneHeader {
        id: header
        Layout.fillWidth: true
        above: Shared.Config.compactSpacing
        title: "Slide"
        detail: root.detail
        open: root.open
        onToggled: root.toggled()
        actions: [
            Shared.ExpandButton {
                objectName: "maximizePreview"
                compact: true
                expanded: root.maximized
                onClicked: root.maximizeRequested()
            }
        ]
    }

    // The largest frame of the slide's ratio that fits, its controls right under it, centred together.
    Item {
        id: area
        visible: root.open
        Layout.fillWidth: true
        Layout.fillHeight: true

        Rectangle {
            anchors.fill: parent
            color: Shared.Config.surfaceViewport
        }

        Item {
            id: space
            y: Math.max(0, Math.floor((height - frame.height) / 2))
            width: area.width
            height: area.height - controls.height - root.spacing

            Rectangle {
                id: frame
                objectName: "slideFrame"
                readonly property real ratio: picture.implicitHeight > 0
                    ? picture.implicitWidth / picture.implicitHeight : 16 / 9
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.floor(Math.max(0, Math.min(space.width, space.height * ratio)))
                height: Math.floor(width / ratio)
                color: Shared.Config.surfaceViewport
                border.color: Shared.Config.border
                Image {
                    id: picture
                    anchors.fill: parent
                    anchors.margins: 1
                    source: root.image ? "file://" + root.image : ""
                    asynchronous: true
                    retainWhileLoading: true
                    fillMode: Image.PreserveAspectFit
                }
                Shared.Caption {
                    anchors.centerIn: parent
                    visible: !root.image
                    text: root.slide ? "Not rendered yet" : "Select a slide"
                    color: Shared.Config.textMuted
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: !!root.slide
                    cursorShape: Qt.PointingHandCursor
                    onDoubleClicked: root.app.openLive()
                }
            }
        }

        // The state of the render, the place in the presentation, and what plays the slide.
        Item {
            id: controls
            objectName: "slideControls"
            readonly property bool narrow: width < 420
            y: space.y + frame.height + root.spacing
            width: parent.width
            implicitHeight: Shared.Config.controlHeight
            height: implicitHeight

            Row {
                id: status
                objectName: "renderState"
                height: parent.height
                spacing: Shared.Config.compactSpacing
                leftPadding: Shared.Config.compactSpacing
                rightPadding: Shared.Config.compactSpacing
                readonly property color tone: root.renderState === "Error" ? Shared.Config.danger
                    : root.renderState === "Rendering" ? Shared.Config.stateWarning
                    : root.renderState === "Outdated" ? Shared.Config.textMuted : Shared.Config.success
                // What the last render left out. Its warnings are counted on the Render log tab.
                readonly property string details: root.backend.renderStatus.skippedCode === true
                    ? "code cells not run" : ""

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 8
                    height: 8
                    radius: 4
                    color: status.tone
                }
                Shared.Caption {
                    visible: !controls.narrow
                    height: parent.height
                    text: root.renderState
                    color: status.tone
                }
                HoverHandler {
                    id: statusHover
                    cursorShape: Qt.PointingHandCursor
                }
                TapHandler { onTapped: root.app.showRenderLog() }
                Shared.StatusTooltip {
                    visible: statusHover.hovered
                    text: [root.renderState, status.details, "Click for the render log"]
                        .filter(text => text).join("\n")
                }
            }

            Row {
                id: navigation
                height: parent.height
                // Centred, unless the sides leave less room on one of them.
                x: Math.max(status.width, Math.min((parent.width - width) / 2,
                    parent.width - playback.width - width))

                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰅁"
                    tooltip: "Previous slide"
                    enabled: !!root.slide && (root.step > 0 || !!root.app.neighbourSlide(-1))
                    onClicked: root.go(-1)
                }
                Shared.Caption {
                    objectName: "slideNumber"
                    height: parent.height
                    visible: !!root.slide
                    text: (root.position !== undefined ? root.position + root.step : "–")
                        + " / " + (root.slide ? root.backend.totals[root.slide.doc] ?? "?" : "?")
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰅂"
                    tooltip: "Next slide"
                    enabled: !!root.slide && (root.step < root.images.length - 1 || !!root.app.neighbourSlide(1))
                    onClicked: root.go(1)
                }
            }

            Row {
                id: playback
                anchors.right: parent.right
                height: parent.height

                Shared.Caption {
                    visible: !controls.narrow
                    height: parent.height
                    rightPadding: Shared.Config.compactSpacing
                    text: "Fragment"
                    color: Shared.Config.textSecondary
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "−"
                    tooltip: "Previous fragment"
                    enabled: !!root.slide && root.fragment !== 0
                    onClicked: root.request(root.step, root.fragment < 0 ? 0 : root.fragment - 1)
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "+"
                    tooltip: "Next fragment"
                    enabled: !!root.slide && root.fragment >= 0 && root.fragment < root.fragments
                    onClicked: root.request(root.step, root.fragment + 1)
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Shared.Config.borderWidth
                    height: parent.height * 0.6
                    color: Shared.Config.border
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰐊"
                    tooltip: "Open the live presentation at this slide"
                    enabled: !!root.slide
                    onClicked: root.app.openLive()
                }
            }
        }
    }
}
