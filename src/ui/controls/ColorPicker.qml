pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import ".." as Shared
import "ColorNotation.js" as Notation

// Chooses a CSS colour: saturation and value on a square, hue and opacity, the value as text and
// the screen pipette. The host places it and calls open(); it answers with accepted() or
// canceled(), and the value comes back in the notation it was given in.
FocusScope {
    id: picker

    property string original: ""
    property string value: ""
    readonly property var color: Notation.parse(value)
    readonly property bool valid: color !== null
    // Hue and saturation are kept apart: black and grey would forget them.
    property real hue: 0
    property real saturation: 0
    property real brightness: 0
    property real alpha: 1
    // The colour under the pointer, printed as #RRGGBB.
    property var pipetteCommand: ["hyprpicker", "--format=hex", "--no-fancy"]
    property string problem: ""
    readonly property bool picking: pipette.running
    signal accepted(string value)
    signal canceled()

    implicitWidth: 260
    implicitHeight: form.implicitHeight + 2 * Shared.Config.controlSpacing

    function open(text) {
        original = text;
        problem = "";
        take(text);
        field.forceActiveFocus();
        field.selectAll();
    }

    // Set the controls from a written value.
    function take(text) {
        value = text;
        field.text = text;
        const read = Notation.parse(text);
        if (!read)
            return;
        const hsv = Notation.rgbToHsv(read.r, read.g, read.b);
        if (hsv.s > 0 && hsv.v > 0)
            hue = hsv.h;
        if (hsv.v > 0)
            saturation = hsv.s;
        brightness = hsv.v;
        alpha = read.a;
    }

    // Write the value from the controls, in the notation of the original.
    function compose() {
        const rgb = Notation.hsvToRgb(hue, saturation, brightness);
        value = Notation.format(Object.assign(rgb, {a: alpha}), original);
        field.text = value;
    }

    function choose(s, v) {
        saturation = Math.max(0, Math.min(1, s));
        brightness = Math.max(0, Math.min(1, v));
        compose();
    }

    function accept() {
        if (valid)
            accepted(value);
    }

    Keys.onEscapePressed: canceled()
    Keys.onReturnPressed: accept()
    Keys.onEnterPressed: accept()

    Process {
        id: pipette
        command: picker.pipetteCommand
        stdout: StdioCollector {
            onStreamFinished: {
                // The pipette knows no opacity: it is kept.
                const found = /#[0-9a-f]{6}/i.exec(text);
                const read = found ? Notation.parse(found[0]) : null;
                if (read)
                    picker.take(Notation.format(Object.assign(read, {a: picker.alpha}), picker.original));
            }
        }
        onExited: code => {
            if (code)
                picker.problem = "The pipette is unavailable.";
        }
    }

    component Checker: Item {
        clip: true
        Grid {
            columns: Math.ceil(parent.width / 6)
            Repeater {
                model: parent.columns * Math.ceil(parent.parent.height / 6)
                delegate: Rectangle {
                    required property int index
                    width: 6
                    height: 6
                    color: (index % parent.columns + Math.floor(index / parent.columns)) % 2 ? "#9a9a9a" : "#d0d0d0"
                }
            }
        }
    }

    component Track: Shared.ThinSlider {
        id: track
        property alias gradient: fill.gradient
        Layout.fillWidth: true
        from: 0
        stepSize: 0
        handleShown: true
        accent: Shared.Config.textPrimary
        background: Item {
            x: track.leftPadding
            y: track.topPadding + track.availableHeight / 2 - height / 2
            width: track.availableWidth
            height: 10
            Checker { anchors.fill: parent }
            Rectangle {
                id: fill
                anchors.fill: parent
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Shared.Config.surfaceRaised
        border.color: Shared.Config.border
        border.width: Shared.Config.borderWidth
        radius: Shared.Config.controlRadius
        MouseArea { anchors.fill: parent }
    }

    ColumnLayout {
        id: form
        x: Shared.Config.controlSpacing
        y: Shared.Config.controlSpacing
        width: parent.width - 2 * Shared.Config.controlSpacing
        spacing: Shared.Config.compactSpacing

        Rectangle {
            id: square
            objectName: "colorSquare"
            Layout.fillWidth: true
            implicitHeight: 150
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: "white" }
                GradientStop { position: 1; color: Qt.hsva(picker.hue / 360, 1, 1, 1) }
            }
            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop { position: 0; color: "transparent" }
                    GradientStop { position: 1; color: "black" }
                }
            }
            Rectangle {
                x: picker.saturation * square.width - width / 2
                y: (1 - picker.brightness) * square.height - height / 2
                width: Shared.Config.sliderHandleSize
                height: width
                radius: width / 2
                color: "transparent"
                border.width: 2
                border.color: picker.brightness > 0.6 && picker.saturation < 0.5 ? "black" : "white"
            }
            MouseArea {
                anchors.fill: parent
                preventStealing: true
                function move(mouse) {
                    picker.choose(mouse.x / width, 1 - mouse.y / height);
                }
                onPressed: mouse => move(mouse)
                onPositionChanged: mouse => move(mouse)
            }
        }

        Track {
            objectName: "hueSlider"
            Accessible.name: "Hue"
            to: 360
            value: picker.hue
            onMoved: {
                picker.hue = value;
                picker.compose();
            }
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: "#ff0000" }
                GradientStop { position: 0.167; color: "#ffff00" }
                GradientStop { position: 0.333; color: "#00ff00" }
                GradientStop { position: 0.5; color: "#00ffff" }
                GradientStop { position: 0.667; color: "#0000ff" }
                GradientStop { position: 0.833; color: "#ff00ff" }
                GradientStop { position: 1; color: "#ff0000" }
            }
        }

        Track {
            id: opacityTrack
            objectName: "alphaSlider"
            Accessible.name: "Opacity"
            to: 1
            value: picker.alpha
            onMoved: {
                picker.alpha = value;
                picker.compose();
            }
            readonly property color solid: Qt.hsva(picker.hue / 360, picker.saturation, picker.brightness, 1)
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: Qt.rgba(opacityTrack.solid.r, opacityTrack.solid.g, opacityTrack.solid.b, 0) }
                GradientStop { position: 1; color: opacityTrack.solid }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing

            // The colour it had, beside the chosen one.
            Item {
                implicitWidth: 2 * Shared.Config.controlHeight
                implicitHeight: Shared.Config.controlHeight
                Checker { anchors.fill: parent }
                Row {
                    Repeater {
                        model: [Notation.parse(picker.original), picker.color]
                        delegate: Rectangle {
                            required property var modelData
                            width: Shared.Config.controlHeight
                            height: Shared.Config.controlHeight
                            color: modelData ? Qt.rgba(modelData.r, modelData.g, modelData.b, modelData.a)
                                : "transparent"
                        }
                    }
                }
            }
            Shared.ThemeField {
                id: field
                objectName: "colorValue"
                readonly property bool keepsKeyboard: true
                Layout.fillWidth: true
                implicitHeight: Shared.Config.controlHeight
                font.pixelSize: Shared.Config.popupFontSecondary
                color: picker.valid ? Shared.Config.text : Shared.Config.danger
                onTextEdited: {
                    const typed = text.trim();
                    if (Notation.parse(typed)) {
                        const at = cursorPosition;
                        picker.take(typed);
                        cursorPosition = at;
                    } else {
                        picker.value = typed;
                    }
                }
                onAccepted: picker.accept()
            }
            Shared.PopupActionButton {
                compact: true
                glyph: "󰈊"
                tooltip: "Pick a colour on the screen"
                enabled: !picker.picking
                onClicked: {
                    picker.problem = "";
                    pipette.running = true;
                }
            }
        }

        Text {
            visible: picker.problem !== ""
            Layout.fillWidth: true
            text: picker.problem
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Shared.Config.danger
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing
            Item { Layout.fillWidth: true }
            Shared.PopupActionButton {
                compact: true
                text: "Cancel"
                onClicked: picker.canceled()
            }
            Shared.PopupActionButton {
                compact: true
                primary: true
                text: "Apply"
                enabled: picker.valid
                onClicked: picker.accept()
            }
        }
    }
}
