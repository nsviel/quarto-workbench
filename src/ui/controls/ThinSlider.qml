import QtQuick
import QtQuick.Controls
import ".." as Shared

Slider {
    id: slider
    required property color accent
    property bool handleShown: false    // else only while pointed at or focused
    from: 0
    to: 100
    stepSize: 1
    implicitHeight: Shared.Config.controlHeight

    background: Shared.Gauge {
        x: slider.leftPadding
        y: slider.topPadding + slider.availableHeight / 2 - height / 2
        width: slider.availableWidth
        fraction: slider.visualPosition
        accent: slider.accent
        animationDuration: 0
    }
    handle: Rectangle {
        x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
        y: slider.topPadding + slider.availableHeight / 2 - height / 2
        width: Shared.Config.sliderHandleSize
        height: width
        radius: width / 2
        color: slider.pressed ? Shared.Config.textPrimary : slider.accent
        opacity: slider.handleShown || slider.hovered || slider.pressed || slider.visualFocus ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Shared.Config.feedbackDuration } }
    }
}
