pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import "../ui" as Shared
import "Logic.js" as Logic
import "Wheel.js" as Wheel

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
        resetWheel();
        const back = toLastState && slide;
        const pages = slide ? app.renderNumbering(slide.doc)?.numbers[slide.id] : null;
        step = back ? Math.max(0, (pages?.length ?? 1) - 1)
            : Math.max(0, part);
        toLastState = false;
        resetFragments();
        if (back)
            app.showPart(step);
    }
    onPartChanged: {
        resetWheel();
        if (step !== Math.max(0, part)) {
            step = Math.max(0, part);
            resetFragments();
        }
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

    readonly property bool traceWheel: Quickshell.env("QWB_WHEEL_TRACE") === "1"
    readonly property real wheelDetentAngle: {
        const value = Number(Quickshell.env("QWB_WHEEL_DETENT_ANGLE"));
        return Number.isInteger(value) && value > 0 ? value : Wheel.notch;
    }
    property real wheelRemainder: 0
    property string wheelMode: ""
    property string wheelSurface: ""
    property bool wheelTurned: false
    property bool applyingWheel: false

    function resetWheel() {
        if (applyingWheel)
            return;
        wheelIdle.stop();
        wheelRemainder = 0;
        wheelTurned = false;
        wheelMode = "";
    }

    Connections {
        target: root.app
        function onSelectionChanged() { root.resetWheel(); }
    }

    function browseWheel(event, surface = "preview") {
        const input = Wheel.input(event);
        const before = traceWheel ? [slide, step, fragment] : null;
        const result = wheelSteps(input, surface);
        event.accepted = result.accepted;
        if (traceWheel)
            Wheel.trace(surface, input, {mode: wheelMode, steps: -result.steps,
                moved: before[0] !== slide || before[1] !== step || before[2] !== fragment,
                remainder: wheelRemainder, accepted: result.accepted, detentAngle: wheelDetentAngle});
    }

    function wheelSteps(input, surface) {
        const mouse = input.device === PointerDevice.Mouse;
        const angular = input.device !== PointerDevice.TouchPad
            && (mouse || !input.phased && !input.hasPixels)
            && !!(input.angles.x || input.angles.y);
        const mode = angular ? "angle" : "gesture";
        // Store gesture travel in angle units, including half-units from integer pixel deltas.
        const delta = angular ? input.angles.y : input.hasPixels
            ? Wheel.vertical(input.pixels) * (Wheel.notch / 48) : Wheel.vertical(input.angles);
        if (wheelSurface !== surface || input.begins || input.ends || input.modifiers !== Qt.NoModifier)
            resetWheel();
        wheelSurface = surface;
        if (input.ends || input.modifiers !== Qt.NoModifier)
            return {accepted: false, steps: 0};
        if (input.momentum || !delta)
            return {accepted: input.momentum, steps: 0};
        if (wheelMode !== mode)
            resetWheel();
        wheelMode = mode;
        if (!angular && !input.phased)
            wheelIdle.restart();
        if (wheelTurned)
            return {accepted: true, steps: 0};

        const threshold = angular ? wheelDetentAngle : Wheel.notch;
        const result = Wheel.accumulate(wheelRemainder, delta, threshold);
        wheelRemainder = result.remainder;
        const steps = angular ? result.steps : Math.sign(result.steps);
        if (steps && !angular)
            wheelTurned = true;
        if (steps) {
            applyingWheel = true;
            try {
                for (let count = 0; count < Math.abs(steps); count++)
                    wheelStep(-Math.sign(steps));
            } finally {
                applyingWheel = false;
            }
        }
        return {accepted: true, steps};
    }

    Timer {
        id: wheelIdle
        interval: 180
        onTriggered: root.resetWheel()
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
