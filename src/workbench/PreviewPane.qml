pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import "../ui" as Shared
import "Logic.js" as Logic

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
    property bool maximized: false
    property string detail: ""      // which slide of which presentation, where the panes around do not say
    readonly property var images: slide ? backend.thumbs[slide.doc]?.[slide.hash] ?? [] : []
    readonly property string image: exact ? exact.path : images[Math.min(step, images.length - 1)] ?? ""

    property bool toLastState: false    // set when stepping back into the previous slide

    onSlideChanged: {
        const back = toLastState && slide;
        const pages = slide ? app.renderNumbering(slide.doc)?.numbers[slide.id] : null;
        step = back ? Math.max(0, (pages?.length ?? 1) - 1)
            : Math.max(0, part);
        toLastState = false;
        resetFragments();
        if (back)
            app.showPart(step);
    }
    onPartChanged: if (step !== Math.max(0, part)) {
        step = Math.max(0, part);
        resetFragments();
    }
    onNumberingChanged: if (numbering) resetFragments()

    function resetFragments() {
        fragment = -1;
        exact = null;
    }

    // The states of a quiz slide first, then the neighbouring slide.
    function go(direction) {
        const next = step + direction;
        if (next >= 0 && next < pages.length) {
            step = next;
            resetFragments();
            app.showPart(next);
            return true;
        }
        const id = app.neighbourSlide(direction);
        if (!id)
            return false;
        toLastState = direction < 0;
        app.showSlide(id, slide.doc);
        return true;
    }

    function wheelStep(direction) {
        const shown = fragment < 0 ? fragments : fragment;
        const next = shown + direction;
        if (next >= 0 && next <= fragments)
            request(step, next);
        else if (go(direction) && direction > 0 && fragments > 0)
            request(step, 0);
    }

    function browseWheel(event) {
        event.accepted = false;
        if (event.modifiers !== Qt.NoModifier)
            return;
        if (event.phase === Qt.ScrollEnd) {
            wheelBurst.reset();
            return;
        }
        if (event.phase === Qt.ScrollBegin)
            wheelBurst.reset();
        if (event.phase === Qt.ScrollMomentum) {
            event.accepted = true;
            return;
        }

        const pixels = event.pixelDelta;
        const angles = event.angleDelta;
        const delta = pixels.x || pixels.y ? pixels : angles;
        if (Math.abs(delta.y) <= Math.abs(delta.x))
            return;

        event.accepted = true;
        const phased = event.phase !== Qt.NoScrollPhase;
        const device = event.device?.type;
        const mouseDetent = !phased && device === PointerDevice.Mouse && Math.abs(angles.y) >= 120;
        if (device !== PointerDevice.TouchPad && (!pixels.y || mouseDetent)) {
            detent.add(angles.y);
            return;
        }

        // A touchpad gesture advances once. Without phases, silence ends the gesture.
        if (!phased)
            wheelBurst.restart();
        if (!wheelBurst.turned) {
            wheelBurst.travel += delta.y / (pixels.y ? 48 : 120);
            if (Math.abs(wheelBurst.travel) >= 1 - 1e-6) {
                wheelBurst.turned = true;
                wheelStep(wheelBurst.travel < 0 ? 1 : -1);
            }
        }
    }

    Timer {
        id: detent
        interval: 90
        property int remainder: 0
        property bool stepped: false

        function add(delta) {
            if (delta * remainder < 0) {
                remainder = 0;
                stepped = false;
            }
            remainder += delta;
            const clicks = Math.trunc(remainder / 120);
            remainder -= clicks * 120;
            if (clicks)
                stepped = true;
            restart();
            for (let count = 0; count < Math.abs(clicks); count++)
                root.wheelStep(clicks < 0 ? 1 : -1);
        }

        // Some wheels report less than 120 for a complete detent. Give split packets a chance
        // to add up, then count a short burst once if it has not already produced a step.
        onTriggered: {
            const delta = stepped ? 0 : remainder;
            remainder = 0;
            stepped = false;
            if (delta)
                root.wheelStep(delta < 0 ? 1 : -1);
        }
    }

    Timer {
        id: wheelBurst
        interval: 180
        property real travel: 0
        property bool turned: false
        function reset() {
            stop();
            travel = 0;
            turned = false;
        }
        onTriggered: reset()
    }

    readonly property string renderState: backend.crash || backend.renderStatus.state === "error" ? "Error"
        : backend.renderStatus.state === "running" ? "Rendering"
        : !app.renderNumbering(slide?.doc ?? backend.current) ? "Outdated" : "Up to date"
    readonly property var numbering: slide ? app.renderNumbering(slide.doc) : null
    readonly property var pages: numbering?.numbers[slide.id] ?? []
    readonly property int fragments: numbering?.fragmentCounts?.[pages[step] - 1] ?? exact?.fragments ?? 0
    readonly property string navigationNumber: {
        if (!slide)
            return "";
        if (numbering)
            return (pages.length ? pages[Math.min(step, pages.length - 1)] : "–") + " / " + numbering.slides;
        const data = backend.trees[slide.doc];
        if (!data)
            return "";
        const source = Logic.numbers(data);
        return "Source " + (source[slide.id] ?? "–") + " / " + Object.keys(source).length;
    }

    function request(nextStep, nextFragment) {
        if (!slide)
            return;
        fragment = nextFragment;
        backend.send("preview", {doc: slide.doc, hash: slide.hash, step: nextStep, fragment: nextFragment});
    }

    function received(event) {
        if (event.type === "preview" && slide && event.doc === slide.doc && event.hash === slide.hash
                && event.step === step && event.fragment === fragment)
            exact = event;
    }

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

    Shared.PanelHeader {
        id: header
        Layout.fillWidth: true
        title: "Slide"
        detail: root.detail
        glyph: ""
        implicitHeight: Shared.Config.tabHeight
    }

    // The largest frame of the slide's ratio that fits, its controls right under it, centred together.
    Item {
        id: area
        Layout.fillWidth: true
        Layout.fillHeight: true

        Item {
            id: space
            y: Math.max(0, Math.floor((height - frame.height) / 2))
            width: area.width
            height: area.height - controls.height - root.spacing

            Item {
                id: frame
                objectName: "slideFrame"
                readonly property real ratio: picture.implicitHeight > 0
                    ? picture.implicitWidth / picture.implicitHeight : 16 / 9
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.floor(Math.max(0, Math.min(space.width, space.height * ratio)))
                height: Math.floor(width / ratio)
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
                    // The preview is a raster capture. Interactive content runs in the live deck
                    // and receives its own scroll events there.
                    onWheel: event => root.browseWheel(event)
                    onDoubleClicked: root.app.openLive()
                }
            }
        }

        // The state of the render, the place in the presentation, and what plays the slide.
        Item {
            id: controls
            objectName: "slideControls"
            readonly property bool narrow: width < Shared.Config.previewCompactWidth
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
                    radius: width / 2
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
                    width: Math.min(implicitWidth, Math.max(0, controls.width - status.width
                        - playback.width - 2 * Shared.Config.controlHeight))
                    text: root.navigationNumber
                    font.family: Shared.Config.codeFontFamily
                }
                Shared.PopupActionButton {
                    compact: true
                    quiet: true
                    glyph: "󰅂"
                    tooltip: "Next slide"
                    enabled: !!root.slide && (root.step < root.pages.length - 1 || !!root.app.neighbourSlide(1))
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
